import Foundation

/// Errors surfaced by the engine bridge.
enum EngineError: LocalizedError {
    case startFailed
    case engine(String)

    var errorDescription: String? {
        switch self {
        case .startFailed: return "Failed to start the WhatsApp engine."
        case .engine(let m): return m
        }
    }
}

/// Swift wrapper over the statically-linked Go engine (libwaengine.a). All calls
/// are direct C-ABI function calls into the same process — there is no
/// subprocess and no socket. Structured results cross the boundary as JSON
/// strings, which we decode into the `Codable` models in Models.swift.
///
/// Every `char*` the engine returns is malloc'd by Go and freed here via
/// `WAEngineFree`.
final class EngineBridge {
    static let shared = EngineBridge()
    private init() {}

    private let decoder = JSONDecoder()

    // MARK: - Lifecycle

    /// Starts the engine against the per-user SQLite store and kicks off the
    /// WhatsApp connection / QR pairing flow.
    func start() throws {
        let rc = withMutableCString(storePath()) { WAEngineStart($0) }
        if rc != 0 { throw EngineError.startFailed }
    }

    // MARK: - Queries

    func health() -> HealthStatus? {
        decode(HealthStatus.self, from: takeString { WAEngineHealth() })
    }

    func chats() -> [Chat] {
        decode([Chat].self, from: takeString { WAEngineChats() }) ?? []
    }

    func messages(chat: String, limit: Int = 200) -> [Message] {
        let json = withMutableCString(chat) { c in
            takeString { WAEngineMessages(c, Int32(limit)) }
        }
        return decode([Message].self, from: json) ?? []
    }

    /// Older page: up to `limit` messages strictly older than `beforeTS` (Unix
    /// ms), oldest-first. Used to page back as the user scrolls up.
    func messages(chat: String, before beforeTS: Int64, limit: Int = 200) -> [Message] {
        let json = withMutableCString(chat) { c in
            takeString { WAEngineMessagesBefore(c, Int64(beforeTS), Int32(limit)) }
        }
        return decode([Message].self, from: json) ?? []
    }

    @discardableResult
    func send(to: String, text: String) throws -> Message {
        let json = withMutableCString(to) { toPtr in
            withMutableCString(text) { textPtr in
                takeString { WAEngineSend(toPtr, textPtr) }
            }
        }
        guard let data = json.data(using: .utf8) else { throw EngineError.engine("empty response") }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? String { throw EngineError.engine(err) }
            if let msgObj = obj["message"],
               let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
               let msg = try? decoder.decode(Message.self, from: msgData) {
                return msg
            }
        }
        throw EngineError.engine("unexpected send response")
    }

    /// Sends an RSVP to an event message (`response` is "going", "maybe" or
    /// "not_going") and returns the refreshed event message — the user's own
    /// response and the updated tally included. Network-backed; call off the main
    /// thread.
    @discardableResult
    func sendEventResponse(chat: String, eventID: String, response: String) throws -> Message {
        let json = withMutableCString(chat) { chatPtr in
            withMutableCString(eventID) { idPtr in
                withMutableCString(response) { respPtr in
                    takeString { WAEngineSendEventResponse(chatPtr, idPtr, respPtr) }
                }
            }
        }
        guard let data = json.data(using: .utf8) else { throw EngineError.engine("empty response") }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? String { throw EngineError.engine(err) }
            if let msgObj = obj["message"],
               let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
               let msg = try? decoder.decode(Message.self, from: msgData) {
                return msg
            }
        }
        throw EngineError.engine("unexpected event-response response")
    }

    /// Uploads a local file and sends it to the chat — images as image messages,
    /// everything else as a document — with an optional caption. Network-backed;
    /// call off the main thread.
    @discardableResult
    func sendMedia(to: String, filePath: String, caption: String) throws -> Message {
        let json = withMutableCString(to) { toPtr in
            withMutableCString(filePath) { pathPtr in
                withMutableCString(caption) { capPtr in
                    takeString { WAEngineSendMedia(toPtr, pathPtr, capPtr) }
                }
            }
        }
        guard let data = json.data(using: .utf8) else { throw EngineError.engine("empty response") }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? String { throw EngineError.engine(err) }
            if let msgObj = obj["message"],
               let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
               let msg = try? decoder.decode(Message.self, from: msgData) {
                return msg
            }
        }
        throw EngineError.engine("unexpected send response")
    }

    /// Uploads a local Opus-in-Ogg file and sends it as a WhatsApp voice note
    /// (a PTT audio message). `seconds` is the clip length and `waveform` is the
    /// up-to-64 amplitude samples (each 0–100) WhatsApp renders under the play
    /// control; pass an empty array to omit it. Network-backed; call off the
    /// main thread.
    @discardableResult
    func sendVoice(to: String, filePath: String, seconds: Int, waveform: [UInt8]) throws -> Message {
        let csv = waveform.map(String.init).joined(separator: ",")
        let json = withMutableCString(to) { toPtr in
            withMutableCString(filePath) { pathPtr in
                withMutableCString(csv) { wavePtr in
                    takeString { WAEngineSendVoice(toPtr, pathPtr, Int32(seconds), wavePtr) }
                }
            }
        }
        guard let data = json.data(using: .utf8) else { throw EngineError.engine("empty response") }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? String { throw EngineError.engine(err) }
            if let msgObj = obj["message"],
               let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
               let msg = try? decoder.decode(Message.self, from: msgData) {
                return msg
            }
        }
        throw EngineError.engine("unexpected send response")
    }

    /// Sends a static location (pin) message with the given coordinates and an
    /// optional place name. Network-backed; call off the main thread.
    @discardableResult
    func sendLocation(to: String, latitude: Double, longitude: Double, name: String) throws -> Message {
        let json = withMutableCString(to) { toPtr in
            withMutableCString(name) { namePtr in
                takeString { WAEngineSendLocation(toPtr, latitude, longitude, namePtr) }
            }
        }
        guard let data = json.data(using: .utf8) else { throw EngineError.engine("empty response") }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? String { throw EngineError.engine(err) }
            if let msgObj = obj["message"],
               let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
               let msg = try? decoder.decode(Message.self, from: msgData) {
                return msg
            }
        }
        throw EngineError.engine("unexpected send response")
    }

    /// Creates and sends a WhatsApp event message. `eventJSON` is the event
    /// payload in EventDetails JSON shape (name + start_ts required). Network-
    /// backed; call off the main thread.
    @discardableResult
    func sendEvent(to: String, eventJSON: String) throws -> Message {
        let json = withMutableCString(to) { toPtr in
            withMutableCString(eventJSON) { evPtr in
                takeString { WAEngineSendEvent(toPtr, evPtr) }
            }
        }
        guard let data = json.data(using: .utf8) else { throw EngineError.engine("empty response") }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? String { throw EngineError.engine(err) }
            if let msgObj = obj["message"],
               let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
               let msg = try? decoder.decode(Message.self, from: msgData) {
                return msg
            }
        }
        throw EngineError.engine("unexpected send response")
    }

    /// Downloads a renderable message's media (image/sticker) on demand and
    /// returns the updated message with `mediaPath` set, or nil on failure.
    /// Network-backed; call off the main thread.
    func downloadMedia(chat: String, id: String) -> Message? {
        let json = withMutableCString(chat) { c in
            withMutableCString(id) { i in
                takeString { WAEngineDownloadMedia(c, i) }
            }
        }
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msgObj = obj["message"],
              let msgData = try? JSONSerialization.data(withJSONObject: msgObj),
              let msg = try? decoder.decode(Message.self, from: msgData) else { return nil }
        return msg
    }

    /// Fetches a chat's profile-photo URL (network-backed; engine caches it).
    /// Returns nil when there is no photo available.
    func avatarURL(chat: String) -> String? {
        let json = withMutableCString(chat) { c in takeString { WAEngineAvatarURL(c) } }
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = obj["url"] as? String, !url.isEmpty else { return nil }
        return url
    }

    func markRead(chat: String) {
        _ = withMutableCString(chat) { WAEngineMarkRead($0) }
    }

    // MARK: - Wallpaper

    /// Stores a chat's custom wallpaper from a local image file and returns the
    /// on-disk cache path of the stored copy. Throws on failure.
    @discardableResult
    func setWallpaper(chat: String, filePath: String) throws -> String {
        let json = withMutableCString(chat) { c in
            withMutableCString(filePath) { p in
                takeString { WAEngineSetWallpaper(c, p) }
            }
        }
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EngineError.engine("unexpected wallpaper response")
        }
        if let err = obj["error"] as? String { throw EngineError.engine(err) }
        if let path = obj["path"] as? String, !path.isEmpty { return path }
        throw EngineError.engine("unexpected wallpaper response")
    }

    /// Returns the on-disk path of a chat's stored wallpaper, or nil when none is
    /// set.
    func wallpaperPath(chat: String) -> String? {
        let json = withMutableCString(chat) { c in takeString { WAEngineWallpaperPath(c) } }
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = obj["path"] as? String, !path.isEmpty else { return nil }
        return path
    }

    /// Removes a chat's custom wallpaper.
    func clearWallpaper(chat: String) {
        _ = withMutableCString(chat) { WAEngineClearWallpaper($0) }
    }

    func logout() {
        _ = WAEngineLogout()
    }

    // MARK: - Event stream

    /// An async sequence of engine events. The engine's NextEvent call blocks,
    /// so we drain it on a dedicated thread and bridge into an AsyncStream.
    func events() -> AsyncStream<EngineEvent> {
        AsyncStream { continuation in
            let thread = Thread {
                while true {
                    guard let ptr = WAEngineNextEvent() else { break }
                    let line = String(cString: ptr)
                    WAEngineFree(ptr)
                    guard let ev = EngineEvent.parse(line: line) else { continue }
                    if case .unknown(let t) = ev, t == "closed" { break }
                    continuation.yield(ev)
                }
                continuation.finish()
            }
            thread.name = "wa-engine-events"
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    // MARK: - Helpers

    private func storePath() -> String {
        let fm = FileManager.default
        let support = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                   appropriateFor: nil, create: true))?
            .appendingPathComponent("WhatsAppUI", isDirectory: true)
            ?? fm.temporaryDirectory.appendingPathComponent("WhatsAppUI")
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("wa.db").path
    }

    /// Calls a C function returning a malloc'd char*, copies it to a Swift
    /// String, and frees the original.
    private func takeString(_ call: () -> UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr = call() else { return "" }
        defer { WAEngineFree(ptr) }
        return String(cString: ptr)
    }

    /// Bridges a Swift String to the `char*` the Go exports expect. The engine
    /// only reads the pointer (C.GoString copies), so casting the const buffer
    /// to mutable is safe.
    private func withMutableCString<R>(_ s: String, _ body: (UnsafeMutablePointer<CChar>) -> R) -> R {
        s.withCString { body(UnsafeMutablePointer(mutating: $0)) }
    }

    private func decode<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }
}
