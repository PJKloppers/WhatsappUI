import SwiftUI
import AppKit
import PhotosUI

/// Right pane: the open conversation. Plain native styling — no glass, no
/// custom colors.
struct ConversationView: View {
    @EnvironmentObject var state: AppState
    /// When set, this view is a dedicated conversation window pinned to one chat.
    /// When nil, it's the main detail pane and follows the sidebar selection.
    var chatID: String? = nil
    @State private var draft: String = ""
    /// Becomes true shortly after a chat opens, so the initial scroll-to-bottom
    /// isn't mistaken for the user scrolling up to load older messages.
    @State private var didInitialLoad = false
    /// The top message id captured before an older page loads, so the scroll
    /// position can be restored after the prepend (no jump).
    @State private var topAnchorID: String?
    /// A file dragged from the OS and awaiting confirmation in the preview sheet.
    @State private var droppedFile: DroppedFile?
    /// True while a drag is hovering over the conversation, to show the drop hint.
    @State private var isDropTargeted = false
    /// Drives the system Photos picker presented from the composer's "+" menu.
    @State private var showPhotoPicker = false
    /// The photo chosen in the Photos picker, loaded to a temp file and routed
    /// into the drop preview sheet.
    @State private var photoItem: PhotosPickerItem?
    /// Drives the MapKit location picker presented from the composer's "+" menu.
    @State private var showLocationPicker = false
    /// Drives the Create Event sheet presented from the composer's "+" menu.
    @State private var showEventCreator = false
    /// Owns the in-progress voice-note recording when the mic button is tapped.
    @StateObject private var recorder = VoiceRecorder()

    /// The chat this view is showing — the pinned `chatID`, or the sidebar
    /// selection when used as the main detail pane.
    private var effectiveChatID: String? { chatID ?? state.selectedChatID }
    private var chat: Chat? { state.chats.first { $0.id == effectiveChatID } }
    private var messages: [Message] { state.messages(for: effectiveChatID) }

    var body: some View {
        if let chat {
            messageScroll
                .background { wallpaperBackground }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    composer
                }
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        ConversationTitleItem(chat: chat, isLive: state.mode == .live)
                    }
                }
                // Solid, always-on navbar using the native Liquid Glass toolbar
                // material (rather than a transparent bar that lets content show
                // through). Applies to both the main detail pane and the dedicated
                // conversation window, which share this view.
                .toolbarBackground(.visible, for: .windowToolbar)
                // Accept files dragged from Finder. We take the first dropped
                // file and present a preview/caption sheet before sending.
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first(where: { $0.isFileURL }) else { return false }
                    droppedFile = DroppedFile(url: url)
                    return true
                } isTargeted: { isDropTargeted = $0 }
                .overlay {
                    if isDropTargeted { dropHint }
                }
                .sheet(item: $droppedFile) { file in
                    FileDropPreview(file: file) { caption in
                        if let chatID = effectiveChatID {
                            state.sendFile(file.url, caption: caption, to: chatID)
                        }
                        droppedFile = nil
                    } onCancel: {
                        droppedFile = nil
                    }
                }
                .sheet(isPresented: $showLocationPicker) {
                    LocationPickerView { latitude, longitude, name in
                        if let chatID = effectiveChatID {
                            state.sendLocation(latitude: latitude, longitude: longitude,
                                               name: name, to: chatID)
                        }
                        showLocationPicker = false
                    } onCancel: {
                        showLocationPicker = false
                    }
                }
                .sheet(isPresented: $showEventCreator) {
                    EventCreatorView { details in
                        if let chatID = effectiveChatID {
                            state.sendEvent(details, to: chatID)
                        }
                        showEventCreator = false
                    } onCancel: {
                        showEventCreator = false
                    }
                }
        } else {
            emptyState
        }
    }

    /// Translucent overlay shown while a file is dragged over the conversation.
    /// Bounded to the conversation pane's content area — it deliberately does not
    /// ignore safe areas, so the tint and dashed border stay within
    /// `ConversationView` and don't bleed under the translucent sidebar or the
    /// toolbar.
    private var dropHint: some View {
        ZStack {
            Theme.brandGreen.opacity(0.12)
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 42, weight: .semibold))
                Text("Drop to send")
                    .font(.title3.weight(.semibold))
            }
            .foregroundStyle(Theme.brandGreen)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Theme.brandGreen, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                .padding(10)
        }
        .clipped()
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    // MARK: - Wallpaper

    /// The chat's custom wallpaper, drawn behind the message list. Scaled to fill
    /// the pane with a subtle scrim so message bubbles stay legible. Renders
    /// nothing (the default background shows through) when no wallpaper is set.
    @ViewBuilder
    private var wallpaperBackground: some View {
        if let path = state.wallpaperPath(for: effectiveChatID),
           let image = WallpaperImageCache.shared.image(at: path) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.16))
                .clipped()
                .ignoresSafeArea()
        }
    }

    // MARK: - Messages

    private var messageScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    // Top sentinel: appearing means the user scrolled to the top,
                    // so fetch the next older page (after the initial load).
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            guard didInitialLoad, let chatID = effectiveChatID else { return }
                            topAnchorID = messages.first?.id
                            state.loadOlderMessages(for: chatID)
                        }
                    ForEach(groupedMessages, id: \.0) { day, msgs in
                        DateSeparator(text: Fmt.daySeparator(day))
                        ForEach(msgs) { msg in
                            MessageBubble(message: msg) { state.ensureMedia(for: msg) }
                                .id(msg.id)
                                // A playing video grows past its frame; raise its
                                // row so it floats above the bubbles below it
                                // instead of being painted over by later rows.
                                .zIndex(state.playingVideoID == msg.id ? 1 : 0)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
            // A new message at the bottom (sent or received) pins to the bottom.
            .onChange(of: messages.last?.id) { _, _ in
                if let last = messages.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            // An older page was prepended (the first id changed): restore the
            // previous top message so the viewport doesn't jump.
            .onChange(of: messages.first?.id) { _, _ in
                if let anchor = topAnchorID {
                    proxy.scrollTo(anchor, anchor: .top)
                    topAnchorID = nil
                }
            }
            .onAppear {
                if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
            // Reset the initial-load guard on open / chat switch, then enable
            // top-paging once the opening scroll has settled.
            .task(id: effectiveChatID) {
                didInitialLoad = false
                try? await Task.sleep(nanoseconds: 800_000_000)
                didInitialLoad = true
            }
        }
    }

    /// Messages grouped by day for the date separators.
    private var groupedMessages: [(Date, [Message])] {
        let groups = Dictionary(grouping: messages) { Fmt.dayKey($0.date) }
        return groups.keys.sorted().map { ($0, groups[$0]!.sorted { $0.ts < $1.ts }) }
    }

    // MARK: - Composer

    /// Whether the draft has sendable content (drives the send button reveal).
    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Floating Liquid Glass composer. The field and send button share a
    /// `GlassContainer` so their glass shapes sample together and morph, and the
    /// whole row floats over the scrolling messages (mounted as a bottom safe-
    /// area inset, so content scrolls underneath the glass).
    private var composer: some View {
        GlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                if recorder.isRecording {
                    recordingBar
                } else {
                    attachButton

                    TextField("Message", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .tint(Theme.brandGreen)
                        .lineLimit(1...5)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .liquidGlass(in: Capsule(), interactive: true)
                        .onSubmit(sendDraft)

                    if canSend {
                        Button(action: sendDraft) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .liquidGlass(in: Circle(), tint: Theme.brandGreen, interactive: true)
                        .transition(.scale.combined(with: .opacity))
                    } else {
                        micButton
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.72), value: canSend)
        .animation(.spring(response: 0.34, dampingFraction: 0.72), value: recorder.isRecording)
        // Photos library picker, presented from the "+" menu. The chosen image
        // is written to a temp file and routed through the drop preview sheet.
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in handlePhotoItem(item) }
    }

    /// The "+" attachment menu shown to the left of the message field. Offers a
    /// photo (from the Photos library) or any document (file picker) — both land
    /// in the drop preview sheet so a caption can be added before sending — plus
    /// a location pin and a "Create Event" sheet that sends a WhatsApp event.
    private var attachButton: some View {
        Menu {
            Button {
                showPhotoPicker = true
            } label: {
                Label("Photo", systemImage: "photo")
            }
            Button {
                pickDocument()
            } label: {
                Label("Document", systemImage: "doc")
            }
            Button {
                showLocationPicker = true
            } label: {
                Label("Location", systemImage: "mappin.and.ellipse")
            }
            Button {
                showEventCreator = true
            } label: {
                Label("Create Event", systemImage: "calendar.badge.plus")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.brandGreen)
                .frame(width: 42, height: 42)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .liquidGlass(in: Circle(), interactive: true)
        .help("Attach a photo, document, location, or event")
    }

    /// Right-side mic button shown when the field is empty. Tapping it starts a
    /// voice-note recording, swapping the composer into the recording bar.
    private var micButton: some View {
        Button(action: startRecording) {
            Image(systemName: "mic.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.brandGreen)
                .frame(width: 42, height: 42)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: Circle(), interactive: true)
        .help("Record a voice message")
    }

    /// Replaces the composer's field while recording: cancel, a live waveform with
    /// the elapsed time, and a send button. Mirrors WhatsApp Desktop's flow.
    private var recordingBar: some View {
        HStack(spacing: 12) {
            Button(action: { recorder.cancel() }) {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.red)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle(), interactive: true)
            .help("Discard recording")

            HStack(spacing: 8) {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .opacity(0.9)
                LiveWaveform(levels: recorder.levels)
                    .frame(maxWidth: .infinity)
                Text(Self.formatElapsed(recorder.elapsed))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .liquidGlass(in: Capsule(), interactive: true)

            Button(action: sendRecording) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle(), tint: Theme.brandGreen, interactive: true)
            .help("Send voice message")
        }
    }

    private func startRecording() {
        Task {
            let ok = await recorder.start()
            if !ok {
                state.errorMessage = "Microphone access is needed to record a voice message. Enable it in System Settings → Privacy & Security → Microphone."
            }
        }
    }

    private func sendRecording() {
        guard let result = recorder.finish() else { return }
        guard let chatID = effectiveChatID else {
            try? FileManager.default.removeItem(at: result.url)
            return
        }
        state.sendVoiceNote(m4aURL: result.url, seconds: result.seconds, to: chatID)
    }

    private static func formatElapsed(_ t: TimeInterval) -> String {
        let total = Int(t)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func sendDraft() {
        guard let chatID = effectiveChatID else { return }
        let text = draft
        draft = ""
        state.send(text, to: chatID)
    }

    /// Presents a file picker for any document; the selection is routed into the
    /// drop preview sheet for a caption before sending.
    private func pickDocument() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        if panel.runModal() == .OK, let url = panel.url {
            droppedFile = DroppedFile(url: url)
        }
    }

    /// Loads a chosen Photos item to a temporary file and hands it to the drop
    /// preview sheet, reusing the same caption-and-send flow as a Finder drop.
    private func handlePhotoItem(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else { return }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(ext)
            guard (try? data.write(to: url)) != nil else { return }
            await MainActor.run {
                photoItem = nil
                droppedFile = DroppedFile(url: url)
            }
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 14) {
            // The app icon, taken straight from the compiled AppIcon.icon.
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
            Text("Select a chat to start messaging")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Your messages are end-to-end encrypted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Toolbar title for the open conversation: the chat's avatar alongside its
/// display name and, for a named 1:1 contact, their phone number. Used as the
/// `principal` toolbar item so it sits centered in the conversation's title bar.
struct ConversationTitleItem: View {
    let chat: Chat
    /// Whether the app is running against the live engine (drives remote avatar
    /// loading); pass `false` for mock data.
    var isLive: Bool = false

    /// Opens the standalone chat-info window when the title is clicked.
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // No custom capsule sizing — the system draws and sizes the toolbar item's
        // glass background around this content. We just lay out the avatar and text
        // naturally and let the navbar handle the rest.
        Button {
            openWindow(id: WindowID.chatInfo, value: chat.id)
        } label: {
            HStack(spacing: 10) {
                Avatar(name: chat.displayName, seed: chat.jid, size: 30, isGroup: chat.isGroup, remote: isLive)
                    .padding(.horizontal, 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(chat.displayName)
                        .font(.headline)
                    if let number {
                        Text(number)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                // Breathing room so the name/number isn't flush against the
                // capsule's trailing rounded end.
                .padding(.trailing, 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show contact info")
    }

    /// Phone number for a named 1:1 contact; nil for groups or when the title is
    /// already the raw number (no name resolved).
    private var number: String? {
        guard !chat.isGroup, let phone = chat.phoneNumber else { return nil }
        guard String(phone.dropFirst()) != chat.displayName else { return nil }
        return phone
    }
}

/// A live, scrolling waveform of recent microphone levels, drawn in the composer
/// while a voice note is being recorded. Newest samples appear at the trailing
/// edge; quiet stretches fall to a thin baseline so the bar still reads as audio.
struct LiveWaveform: View {
    let levels: [CGFloat]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 2) {
                ForEach(levels.indices, id: \.self) { i in
                    Capsule()
                        .fill(Theme.brandGreen)
                        .frame(width: 2.5, height: max(3, levels[i] * geo.size.height))
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
            .animation(.linear(duration: 0.08), value: levels)
        }
        .frame(height: 24)
    }
}

/// The centered date / "Today" pill that separates message days.
struct DateSeparator: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
    }
}

// MARK: - Wallpaper cache

/// Caches decoded wallpaper images by file path. The engine embeds an update
/// timestamp in each wallpaper's filename, so a changed wallpaper produces a new
/// path (and key) and the stale image is naturally evicted.
final class WallpaperImageCache {
    static let shared = WallpaperImageCache()
    private let cache = NSCache<NSString, NSImage>()

    func image(at path: String) -> NSImage? {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

// MARK: - File drop

/// A file awaiting confirmation in the drop preview sheet. Wraps the URL so it
/// can drive a SwiftUI `.sheet(item:)`.
struct DroppedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Confirmation sheet shown when a file is dropped onto a conversation. Previews
/// the file (image thumbnail or document card), lets the user add a caption, and
/// sends or cancels.
struct FileDropPreview: View {
    let file: DroppedFile
    /// Called with the caption when the user confirms the send.
    let onSend: (String) -> Void
    let onCancel: () -> Void

    @State private var caption: String = ""
    @FocusState private var captionFocused: Bool

    private var isImage: Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff"]
            .contains(file.url.pathExtension.lowercased())
    }

    private var fileSize: String? {
        guard let size = try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    var body: some View {
        VStack(spacing: 0) {
            preview
                .frame(maxWidth: .infinity)
                .frame(height: 280)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            HStack(spacing: 10) {
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)

                TextField("Add a caption", text: $caption, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...4)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .liquidGlass(in: Capsule(), interactive: true)
                    .focused($captionFocused)
                    .onSubmit { onSend(caption) }

                Button(action: { onSend(caption) }) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .liquidGlass(in: Circle(), tint: Theme.brandGreen, interactive: true)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(14)
        }
        .frame(width: 460)
        .onAppear { captionFocused = true }
    }

    @ViewBuilder
    private var preview: some View {
        VStack(spacing: 16) {
            if isImage, let image = NSImage(contentsOf: file.url) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                FileThumbnail(url: file.url)
                    .scaleEffect(1.6)
                    .frame(height: 90)
            }

            VStack(spacing: 4) {
                Text(file.url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let fileSize {
                    Text(fileSize)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
        }
        .padding(24)
    }
}

// MARK: - Previews

/// Previews the toolbar title item inside a real `NavigationStack` toolbar so the
/// system-drawn navbar background renders around it. Shows a named 1:1 contact
/// (two lines: name + number) and a group (single line) side by side.
#Preview("Toolbar title item") {
    let contact = Chat(jid: "27747758922@s.whatsapp.net", name: "Paul Kloppers",
                       isGroup: false, lastMessageText: "", lastMessageTS: 0,
                       lastMessageFromMe: false, unreadCount: 0)
    let group = Chat(jid: "sdapotch@g.us", name: "SDA Potch",
                     isGroup: true, lastMessageText: "", lastMessageTS: 0,
                     lastMessageFromMe: false, unreadCount: 0)

    return VStack(spacing: 24) {
        NavigationStack {
            Color.clear
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        ConversationTitleItem(chat: contact, isLive: false)
                    }
                }
        }
        .frame(height: 120)

        NavigationStack {
            Color.clear
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        ConversationTitleItem(chat: group, isLive: false)
                    }
                }
        }
        .frame(height: 120)
    }
    .frame(width: 460)
}
