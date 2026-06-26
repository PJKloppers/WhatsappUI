import SwiftUI
import AppKit

/// Drives the whole UI. Runs in one of two modes:
///  - `.mock`  — fixtures from MockData (no engine), used for design/preview.
///  - `.live`  — talks to the linked-in Go engine via EngineBridge.
@MainActor
final class AppState: ObservableObject {
    enum Mode { case mock, live }

    /// High-level authentication state surfaced to the UI.
    enum AuthState: Equatable {
        case connecting
        case needsPairing   // show QR
        case ready          // paired + connected
        case loggedOut
    }

    enum ChatFilter: String, CaseIterable { case all = "All", favourites = "Favourites", groups = "Groups", notGroups = "!Groups" }

    @Published var chats: [Chat] = []
    @Published var selectedChatID: String? {
        didSet {
            // Fires synchronously on assignment — before SwiftUI tears down the
            // previous chat's bubbles — so a video playing in the chat being left
            // can be popped out to PiP while its player is still alive.
            guard oldValue != selectedChatID, let left = oldValue else { return }
            onChatSwitch?(left)
        }
    }
    /// Invoked when the selected chat changes, with the chat just left. Wired up
    /// by `RootView` to hand a still-playing video to the PiP coordinator.
    var onChatSwitch: ((_ leftChat: String) -> Void)?
    /// Loaded messages keyed by chat JID. The main detail pane reads the entry
    /// for `selectedChatID`; each dedicated conversation window (see
    /// `ConversationWindow`) reads the entry for its own pinned chat, so several
    /// conversations can be open and live-updating at once.
    @Published var messagesByChat: [String: [Message]] = [:]
    /// On-disk wallpaper image paths keyed by chat JID. An absent entry means the
    /// chat uses the default conversation background. Populated lazily when a
    /// conversation opens (see `loadWallpaper`).
    @Published var wallpapersByChat: [String: String] = [:]
    @Published var auth: AuthState = .connecting
    @Published var qrCode: String?
    /// Briefly true right after a successful QR scan, so the login screen can
    /// play a "Linked!" success reaction before switching to the main UI.
    @Published var pairingSucceeded: Bool = false
    @Published var selfJID: String = ""
    @Published var searchText: String = ""
    @Published var filter: ChatFilter = .all
    @Published var errorMessage: String?
    @Published var showSettings: Bool = false

    /// The message id of the video that is currently playing, if any. A playing
    /// video grows past its frame, so its row needs to paint above neighbouring
    /// bubbles — the conversation list reads this to raise that row's `zIndex`.
    @Published var playingVideoID: String?

    // Initial history-sync progress.
    @Published var syncing: Bool = false
    @Published var syncCount: Int = 0
    @Published var syncTotal: Int = 0
    @Published var initialSyncDone: Bool = false

    /// Whether to show the full-screen sync experience: only on a fresh link
    /// (no chats yet), never for returning users who already have data.
    var showSyncScreen: Bool {
        mode == .live && syncing && !initialSyncDone && chats.isEmpty
    }

    let mode: Mode
    private let engine = EngineBridge.shared
    /// Resolves chat names against the macOS Contacts app. A saved contact name
    /// overrides the WhatsApp name (see `refreshChats`).
    private let systemContacts = SystemContacts()
    private var eventsTask: Task<Void, Never>?
    /// Keys ("chatJID|id") of media downloads currently in flight, so a bubble
    /// re-appearing doesn't kick off duplicate fetches.
    private var mediaInFlight: Set<String> = []

    /// Chats with an older-history page currently loading, to avoid duplicate
    /// scroll-triggered fetches.
    private var loadingOlder: Set<String> = []
    /// Chats whose locally stored history is fully loaded (paging hit the top).
    private var reachedTopOfHistory: Set<String> = []

    init(mode: Mode) {
        self.mode = mode
    }

    var selectedChat: Chat? { chats.first { $0.id == selectedChatID } }

    /// Whether Contacts access has been granted (gates the "Add to Contacts" UI).
    var contactsAuthorized: Bool { systemContacts.isAuthorized }

    /// Full details of the macOS contact linked to a chat, for the info window.
    /// `nil` when the chat isn't linked to a saved contact or access is denied.
    func contactCard(for chat: Chat) async -> ContactCard? {
        await systemContacts.card(for: chat)
    }

    /// Saves a new macOS contact (from the info window's add form). On success the
    /// contacts index refreshes, so the chat links to the new contact and the list
    /// picks up the saved name. Returns `false` if the save fails.
    func addToContacts(givenName: String, familyName: String, phone: String,
                       organization: String, imageData: Data?) async -> Bool {
        await systemContacts.addContact(givenName: givenName, familyName: familyName,
                                        phone: phone, organization: organization,
                                        imageData: imageData)
    }

    /// Messages currently loaded for a given chat (empty if not yet opened).
    func messages(for chatID: String?) -> [Message] {
        guard let chatID else { return [] }
        return messagesByChat[chatID] ?? []
    }

    var filteredChats: [Chat] {
        var result = chats
        switch filter {
        case .all:
            break
        case .favourites:
            // Without server-side favourites, treat unread/recent as favourites.
            result = result.filter { $0.unreadCount > 0 || $0.lastMessageFromMe }
        case .groups:
            result = result.filter { $0.isGroup }
        case .notGroups:
            result = result.filter { !$0.isGroup }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            result = result.filter {
                $0.displayName.lowercased().contains(q) || $0.jid.lowercased().contains(q)
            }
        }
        return result
    }

    // MARK: - Bootstrap

    func bootstrap() {
        switch mode {
        case .mock:
            loadMock()
        case .live:
            // Overlay macOS Contacts names; re-apply whenever the address book
            // finishes loading or changes.
            systemContacts.onUpdate = { [weak self] in self?.refreshChats() }
            systemContacts.requestAccess()
            startEngine()
        }
    }

    private func loadMock() {
        chats = MockData.chats
        auth = .ready
        selfJID = "me@s.whatsapp.net"
        // Open the conversation shown in the reference screenshot.
        select(chatID: "27822281816@s.whatsapp.net")
    }

    private func startEngine() {
        do {
            try engine.start()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        observeEvents()
        refreshHealth()
        refreshChats()
    }

    // MARK: - Live event handling

    private func observeEvents() {
        eventsTask = Task { [weak self] in
            guard let stream = self?.engine.events() else { return }
            for await event in stream {
                await self?.handle(event)
            }
        }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .qr(let code):
            qrCode = code
            auth = .needsPairing
        case .auth(let state):
            switch state {
            case "paired", "connected":
                handlePaired()
            case "logged_out":
                auth = .loggedOut
                qrCode = nil
            case "connecting":
                if auth != .ready { auth = .connecting }
            default:
                break
            }
        case .message(let msg):
            ingest(message: msg)
        case .chatsUpdated:
            // Background history backfill may have added older messages, so let
            // conversations page back into them again on scroll.
            reachedTopOfHistory.removeAll()
            refreshChats()
        case .sync(let phase, let count, let total):
            switch phase {
            case "start":
                syncing = true
                if total > 0 { syncTotal = total }
            case "progress":
                syncing = true
                syncCount = count
                if total > 0 { syncTotal = total }
            case "done":
                syncing = false
                initialSyncDone = true
                if count > 0 { syncCount = count }
                refreshChats()
            default:
                break
            }
        case .ping, .unknown:
            break
        }
    }

    /// Merge a single incoming message into any open conversation + the chat list.
    private func ingest(message msg: Message) {
        if var loaded = messagesByChat[msg.chatJID] {
            if let idx = loaded.firstIndex(where: { $0.id == msg.id }) {
                loaded[idx] = msg
            } else {
                loaded.append(msg)
                loaded.sort { $0.ts < $1.ts }
            }
            messagesByChat[msg.chatJID] = loaded
        }
        refreshChats()
    }

    /// Handles a successful pairing. On a fresh link (we were showing the QR),
    /// flashes the "Linked!" reaction for a beat before advancing to the main UI;
    /// for already-authenticated reconnects this is a no-op.
    private func handlePaired() {
        guard auth != .ready else { return }
        guard !pairingSucceeded else { return }
        pairingSucceeded = true
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            await MainActor.run {
                guard let self else { return }
                self.qrCode = nil
                self.pairingSucceeded = false
                self.auth = .ready
                self.refreshHealth()
                self.refreshChats()
            }
        }
    }

    // MARK: - Media

    /// Ensures an inline-renderable image/sticker has been downloaded, fetching
    /// it on a background thread and merging the result back into the open
    /// conversation. No-op for mock mode, non-image media, or already-downloaded
    /// messages. Audio and documents are fetched on demand via `download(_:)`
    /// instead, so they aren't auto-pulled here.
    func ensureMedia(for msg: Message) {
        guard mode == .live, msg.isRenderableImage, msg.mediaPath.isEmpty else { return }
        let key = msg.chatJID + "|" + msg.id
        guard !mediaInFlight.contains(key) else { return }
        mediaInFlight.insert(key)
        let chatID = msg.chatJID, id = msg.id
        let engine = self.engine
        Task.detached(priority: .utility) { [weak self] in
            let updated = engine.downloadMedia(chat: chatID, id: id)
            await MainActor.run {
                self?.mediaInFlight.remove(key)
                if let updated { self?.applyMediaUpdate(updated) }
            }
        }
    }

    /// Downloads a message's media on demand in response to an explicit user
    /// action (e.g. tapping a document's Download button) and merges the result
    /// back into the open conversation. Unlike `ensureMedia`, this is not gated
    /// to auto-fetchable types, so it works for documents/audio the user chooses
    /// to fetch. Returns the updated message on success, or nil if the download
    /// failed (so the caller can show a retry state).
    @discardableResult
    func download(_ msg: Message) async -> Message? {
        guard mode == .live else { return nil }
        let chatID = msg.chatJID, id = msg.id
        let engine = self.engine
        let updated = await Task.detached(priority: .userInitiated) {
            engine.downloadMedia(chat: chatID, id: id)
        }.value
        if let updated, !updated.mediaPath.isEmpty {
            await MainActor.run { self.applyMediaUpdate(updated) }
            return updated
        }
        return nil
    }

    /// Replaces a message in any open conversation once its media is downloaded.
    private func applyMediaUpdate(_ msg: Message) {
        guard var loaded = messagesByChat[msg.chatJID],
              let idx = loaded.firstIndex(where: { $0.id == msg.id }) else { return }
        loaded[idx] = msg
        messagesByChat[msg.chatJID] = loaded
    }

    // MARK: - Wallpaper

    /// The custom wallpaper image path for a chat, or nil for the default
    /// background.
    func wallpaperPath(for chatID: String?) -> String? {
        guard let chatID else { return nil }
        return wallpapersByChat[chatID]
    }

    /// Loads a chat's stored wallpaper path from the engine into
    /// `wallpapersByChat`. No-op in mock mode, where wallpapers are set directly.
    func loadWallpaper(for chatID: String) {
        guard mode == .live else { return }
        let engine = self.engine
        Task.detached(priority: .utility) { [weak self] in
            let path = engine.wallpaperPath(chat: chatID)
            await MainActor.run {
                if let path {
                    self?.wallpapersByChat[chatID] = path
                } else {
                    self?.wallpapersByChat.removeValue(forKey: chatID)
                }
            }
        }
    }

    /// Sets a chat's custom wallpaper from a chosen image file. In mock mode the
    /// picked file is used directly so the UI can be exercised without the engine.
    func setWallpaper(_ url: URL, for chatID: String) {
        switch mode {
        case .mock:
            wallpapersByChat[chatID] = url.path
        case .live:
            let engine = self.engine
            let path = url.path
            Task { [weak self] in
                guard let self else { return }
                do {
                    let stored = try await Task.detached {
                        try engine.setWallpaper(chat: chatID, filePath: path)
                    }.value
                    await MainActor.run { self.wallpapersByChat[chatID] = stored }
                } catch {
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    /// Removes a chat's custom wallpaper, restoring the default background.
    func clearWallpaper(for chatID: String) {
        wallpapersByChat.removeValue(forKey: chatID)
        guard mode == .live else { return }
        let engine = self.engine
        Task.detached { engine.clearWallpaper(chat: chatID) }
    }

    // MARK: - Actions

    /// Selects a chat in the main window's sidebar and loads its messages.
    func select(chatID: String) {
        selectedChatID = chatID
        loadMessages(for: chatID)
    }

    /// Opens a conversation for a dedicated window without disturbing the main
    /// window's sidebar selection. Loads (or refreshes) its messages and clears
    /// its unread badge, just like selecting it.
    func openConversation(chatID: String) {
        loadMessages(for: chatID)
    }

    /// Loads a chat's messages into `messagesByChat`, marking it read.
    private func loadMessages(for chatID: String) {
        // Reopening reloads the latest page, so paging can resume from the top.
        loadingOlder.remove(chatID)
        reachedTopOfHistory.remove(chatID)
        switch mode {
        case .mock:
            messagesByChat[chatID] = MockData.messages(for: chatID)
        case .live:
            messagesByChat[chatID] = engine.messages(chat: chatID)
            engine.markRead(chat: chatID)
            if let idx = chats.firstIndex(where: { $0.id == chatID }) {
                chats[idx].unreadCount = 0
            }
        }
        loadWallpaper(for: chatID)
    }

    /// Pages further back in a conversation: loads the next chunk of messages
    /// older than the oldest one currently loaded and prepends them. Called when
    /// the user scrolls to the top. No-op in mock mode, while a load is already
    /// in flight, or once the top of stored history has been reached.
    func loadOlderMessages(for chatID: String) {
        guard mode == .live,
              !loadingOlder.contains(chatID),
              !reachedTopOfHistory.contains(chatID),
              let oldest = messagesByChat[chatID]?.first else { return }
        loadingOlder.insert(chatID)
        let beforeTS = oldest.ts
        let engine = self.engine
        Task.detached(priority: .userInitiated) { [weak self] in
            let older = engine.messages(chat: chatID, before: beforeTS, limit: 200)
            await MainActor.run {
                guard let self else { return }
                self.loadingOlder.remove(chatID)
                var loaded = self.messagesByChat[chatID] ?? []
                let existing = Set(loaded.map { $0.id })
                let fresh = older.filter { !existing.contains($0.id) }
                if fresh.isEmpty {
                    self.reachedTopOfHistory.insert(chatID)
                    return
                }
                loaded.insert(contentsOf: fresh, at: 0)
                self.messagesByChat[chatID] = loaded
            }
        }
    }

    func send(_ text: String, to chatID: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        switch mode {
        case .mock:
            let m = Message(chatJID: chatID, id: UUID().uuidString, senderJID: selfJID,
                            senderName: "", fromMe: true, text: trimmed, mediaType: "",
                            ts: Int64(Date().timeIntervalSince1970 * 1000))
            messagesByChat[chatID, default: []].append(m)
        case .live:
            Task { [weak self] in
                guard let self else { return }
                do {
                    let sent = try await Task.detached { try self.engine.send(to: chatID, text: trimmed) }.value
                    await MainActor.run { self.ingest(message: sent) }
                } catch {
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    /// Sends a file dropped onto the conversation. Images go out as image
    /// messages, everything else as a document; `caption` is attached to the
    /// message. In mock mode the message is synthesized locally so the drop UI
    /// can be exercised without the engine.
    func sendFile(_ url: URL, caption: String, to chatID: String) {
        let trimmedCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = url.path

        switch mode {
        case .mock:
            let isImage = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
                .contains(url.pathExtension.lowercased())
            let m = Message(chatJID: chatID, id: UUID().uuidString, senderJID: selfJID,
                            senderName: "", fromMe: true, text: trimmedCaption,
                            mediaType: isImage ? "image" : "document", mediaPath: path,
                            ts: Int64(Date().timeIntervalSince1970 * 1000))
            messagesByChat[chatID, default: []].append(m)
        case .live:
            Task { [weak self] in
                guard let self else { return }
                do {
                    let sent = try await Task.detached {
                        try self.engine.sendMedia(to: chatID, filePath: path, caption: trimmedCaption)
                    }.value
                    await MainActor.run { self.ingest(message: sent) }
                } catch {
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    /// Sends a location (pin) message — the coordinates picked in the composer's
    /// "+" → Location sheet, with an optional place `name` shown on the bubble.
    /// Mirrors `sendFile`: mock appends locally; live dispatches to the engine.
    func sendLocation(latitude: Double, longitude: Double, name: String, to chatID: String) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        switch mode {
        case .mock:
            let m = Message(chatJID: chatID, id: UUID().uuidString, senderJID: selfJID,
                            senderName: "", fromMe: true, text: trimmedName,
                            mediaType: "location", latitude: latitude, longitude: longitude,
                            ts: Int64(Date().timeIntervalSince1970 * 1000))
            messagesByChat[chatID, default: []].append(m)
        case .live:
            Task { [weak self] in
                guard let self else { return }
                do {
                    let sent = try await Task.detached {
                        try self.engine.sendLocation(to: chatID, latitude: latitude,
                                                     longitude: longitude, name: trimmedName)
                    }.value
                    await MainActor.run { self.ingest(message: sent) }
                } catch {
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    /// Sends a WhatsApp event created in the composer's "+" → Create Event sheet.
    /// `details` carries the name, start/end, optional description, location and
    /// join link. Mirrors `sendLocation`: mock appends a local event bubble so the
    /// flow can be exercised offline; live encodes the event to JSON and hands it
    /// to the engine, then ingests the sent event message.
    func sendEvent(_ details: EventDetails, to chatID: String) {
        switch mode {
        case .mock:
            let m = Message(chatJID: chatID, id: UUID().uuidString, senderJID: selfJID,
                            senderName: "", fromMe: true, text: details.name,
                            mediaType: "event", event: details,
                            ts: Int64(Date().timeIntervalSince1970 * 1000))
            messagesByChat[chatID, default: []].append(m)
        case .live:
            guard let data = try? JSONEncoder().encode(details),
                  let eventJSON = String(data: data, encoding: .utf8) else {
                errorMessage = "Couldn't encode the event."
                return
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let sent = try await Task.detached {
                        try self.engine.sendEvent(to: chatID, eventJSON: eventJSON)
                    }.value
                    await MainActor.run { self.ingest(message: sent) }
                } catch {
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    /// Sends a recorded voice note. The mic produces an `.m4a`; off the main
    /// thread we convert it to Opus-in-Ogg, derive the waveform, hand it to the
    /// engine as a PTT audio message, and clean up the temp files. In mock mode
    /// the raw recording is appended locally so the UI can be exercised offline.
    func sendVoiceNote(m4aURL: URL, seconds: Int, to chatID: String) {
        switch mode {
        case .mock:
            let m = Message(chatJID: chatID, id: UUID().uuidString, senderJID: selfJID,
                            senderName: "", fromMe: true, text: "",
                            mediaType: "audio", mediaPath: m4aURL.path,
                            ts: Int64(Date().timeIntervalSince1970 * 1000))
            messagesByChat[chatID, default: []].append(m)
        case .live:
            Task { [weak self] in
                guard let self else { return }
                do {
                    let sent = try await Task.detached { () throws -> Message in
                        let prepared = try VoiceNoteEncoder.prepare(m4aURL: m4aURL, seconds: seconds)
                        defer {
                            try? FileManager.default.removeItem(at: m4aURL)
                            try? FileManager.default.removeItem(at: prepared.oggURL)
                        }
                        return try self.engine.sendVoice(to: chatID, filePath: prepared.oggURL.path,
                                                         seconds: prepared.seconds,
                                                         waveform: prepared.waveform)
                    }.value
                    await MainActor.run { self.ingest(message: sent) }
                } catch {
                    try? FileManager.default.removeItem(at: m4aURL)
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    /// Sends an RSVP ("going" | "maybe" | "not_going") to an event message and
    /// merges the refreshed event (own response + updated tally) back into the
    /// open conversation. In mock mode the response is applied locally so the UI
    /// can be exercised without the engine.
    func respondToEvent(_ response: String, eventID: String, in chatID: String) {
        switch mode {
        case .mock:
            guard var loaded = messagesByChat[chatID],
                  let idx = loaded.firstIndex(where: { $0.id == eventID }),
                  var ev = loaded[idx].event else { return }
            ev.responses.removeAll { $0.responderJID == selfJID }
            ev.responses.append(EventResponse(responderJID: selfJID, responderName: "You",
                                              response: response,
                                              ts: Int64(Date().timeIntervalSince1970 * 1000)))
            ev.myResponse = response
            loaded[idx].event = ev
            messagesByChat[chatID] = loaded
        case .live:
            Task { [weak self] in
                guard let self else { return }
                do {
                    let updated = try await Task.detached {
                        try self.engine.sendEventResponse(chat: chatID, eventID: eventID, response: response)
                    }.value
                    await MainActor.run { self.ingest(message: updated) }
                } catch {
                    await MainActor.run { self.errorMessage = error.localizedDescription }
                }
            }
        }
    }

    func logout() {
        guard mode == .live else { return }
        engine.logout()
        auth = .loggedOut
    }

    // MARK: - Refreshers

    private func refreshHealth() {
        guard mode == .live, let h = engine.health() else { return }
        selfJID = h.jid
        if h.authenticated { auth = .ready }
    }

    private func refreshChats() {
        guard mode == .live else { return }
        let fetched = engine.chats()
        // A saved macOS contact name wins over the WhatsApp name; chats with no
        // matching contact keep whatever the engine resolved.
        chats = fetched.map { chat in
            guard let contactName = systemContacts.name(for: chat) else { return chat }
            var c = chat
            c.name = contactName
            return c
        }
        // Refresh every open conversation in case new messages arrived.
        for chatID in Array(messagesByChat.keys) {
            messagesByChat[chatID] = engine.messages(chat: chatID)
        }
    }
}
