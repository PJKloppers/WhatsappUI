import Foundation

// MARK: - Wire models
//
// The Go engine is statically linked into this app as a single binary (see
// engine/cbridge.go, built with `go build -buildmode=c-archive`). Even though
// there is no separate process, structured results still cross the C ABI as
// JSON strings — Swift can't share Go's struct memory directly. These Codable
// types are the Swift side of that one JSON contract; their field names map 1:1
// to the Go `json:"..."` tags in engine/store.go and engine/hub.go. Keep the
// two in sync when the engine schema changes.

/// A single chat row for the chat list.
struct Chat: Codable, Identifiable, Equatable {
    let jid: String
    var name: String
    var isGroup: Bool
    var lastMessageText: String
    var lastMessageTS: Int64
    var lastMessageFromMe: Bool
    var unreadCount: Int

    var id: String { jid }

    enum CodingKeys: String, CodingKey {
        case jid, name
        case isGroup = "is_group"
        case lastMessageText = "last_message_text"
        case lastMessageTS = "last_message_ts"
        case lastMessageFromMe = "last_message_from_me"
        case unreadCount = "unread_count"
    }

    /// Display name fallback when the engine hasn't resolved one yet.
    var displayName: String {
        if !name.isEmpty { return name }
        // Render the bare user part of the JID (e.g. "27822281816").
        return jid.split(separator: "@").first.map(String.init) ?? jid
    }

    /// The contact's phone number — but only when the JID actually encodes one.
    /// `@s.whatsapp.net` JIDs carry the E.164 number in their user part; `@lid`
    /// (linked-identity), `@g.us` (group) and other servers use opaque IDs that
    /// are NOT phone numbers, so those return nil instead of a misleading value.
    var phoneNumber: String? {
        let parts = jid.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "s.whatsapp.net" else { return nil }
        let user = String(parts[0])
        guard !user.isEmpty, user.allSatisfy(\.isNumber) else { return nil }
        return "+" + user
    }

    var lastMessageDate: Date {
        Date(timeIntervalSince1970: TimeInterval(lastMessageTS) / 1000)
    }
}

/// A single message inside a conversation.
struct Message: Codable, Identifiable, Equatable {
    let chatJID: String
    let id: String
    let senderJID: String
    var senderName: String
    let fromMe: Bool
    var text: String
    var mediaType: String
    /// Local file path to downloaded media (image/sticker), or "" when absent or
    /// not yet downloaded. The engine fills this in asynchronously and rebroadcasts.
    var mediaPath: String = ""
    /// Coordinates of a "location" message; both 0 for other message types.
    var latitude: Double = 0
    var longitude: Double = 0
    /// Details of an "event" message; nil for every other message type.
    var event: EventDetails? = nil
    let ts: Int64

    enum CodingKeys: String, CodingKey {
        case chatJID = "chat_jid"
        case id
        case senderJID = "sender_jid"
        case senderName = "sender_name"
        case fromMe = "from_me"
        case text
        case mediaType = "media_type"
        case mediaPath = "media_path"
        case latitude
        case longitude
        case event
        case ts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chatJID = try c.decode(String.self, forKey: .chatJID)
        id = try c.decode(String.self, forKey: .id)
        senderJID = try c.decode(String.self, forKey: .senderJID)
        senderName = try c.decode(String.self, forKey: .senderName)
        fromMe = try c.decode(Bool.self, forKey: .fromMe)
        text = try c.decode(String.self, forKey: .text)
        mediaType = try c.decode(String.self, forKey: .mediaType)
        mediaPath = try c.decodeIfPresent(String.self, forKey: .mediaPath) ?? ""
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude) ?? 0
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude) ?? 0
        event = try c.decodeIfPresent(EventDetails.self, forKey: .event)
        ts = try c.decode(Int64.self, forKey: .ts)
    }

    /// Memberwise initializer (the custom `init(from:)` above suppresses the
    /// synthesized one). Used by mock data and locally-constructed messages.
    init(chatJID: String, id: String, senderJID: String, senderName: String,
         fromMe: Bool, text: String, mediaType: String, mediaPath: String = "",
         latitude: Double = 0, longitude: Double = 0, event: EventDetails? = nil,
         ts: Int64) {
        self.chatJID = chatJID
        self.id = id
        self.senderJID = senderJID
        self.senderName = senderName
        self.fromMe = fromMe
        self.text = text
        self.mediaType = mediaType
        self.mediaPath = mediaPath
        self.latitude = latitude
        self.longitude = longitude
        self.event = event
        self.ts = ts
    }

    var date: Date { Date(timeIntervalSince1970: TimeInterval(ts) / 1000) }

    /// Coarse media classification for bubble rendering.
    var isMedia: Bool { !mediaType.isEmpty }

    /// File URL for downloaded media, when available.
    var mediaURL: URL? { mediaPath.isEmpty ? nil : URL(fileURLWithPath: mediaPath) }

    /// Whether this message should render as an inline image.
    var isRenderableImage: Bool { mediaType == "image" || mediaType == "sticker" }

    /// Whether this message is a WhatsApp event (calendar invite) bubble.
    var isEvent: Bool { mediaType == "event" }
}

// MARK: - Events
//
// A WhatsApp "event": a scheduled gathering posted in a chat that members RSVP
// to. Mirrors the engine's EventDetails (store.go). Field names map 1:1 to its
// `json:"..."` tags.

/// The details of an event message, including its current RSVPs.
struct EventDetails: Codable, Equatable {
    var name: String
    var description: String = ""
    /// Unix-ms start/end. 0 means "unset".
    var startTS: Int64 = 0
    var endTS: Int64 = 0
    var joinLink: String = ""
    var latitude: Double = 0
    var longitude: Double = 0
    var locationName: String = ""
    var isCanceled: Bool = false
    var isCall: Bool = false
    var responses: [EventResponse] = []
    /// The user's own RSVP: "going" | "maybe" | "not_going" | "" (none).
    var myResponse: String = ""

    enum CodingKeys: String, CodingKey {
        case name, description
        case startTS = "start_ts"
        case endTS = "end_ts"
        case joinLink = "join_link"
        case latitude, longitude
        case locationName = "location_name"
        case isCanceled = "is_canceled"
        case isCall = "is_call"
        case responses
        case myResponse = "my_response"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        startTS = try c.decodeIfPresent(Int64.self, forKey: .startTS) ?? 0
        endTS = try c.decodeIfPresent(Int64.self, forKey: .endTS) ?? 0
        joinLink = try c.decodeIfPresent(String.self, forKey: .joinLink) ?? ""
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude) ?? 0
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude) ?? 0
        locationName = try c.decodeIfPresent(String.self, forKey: .locationName) ?? ""
        isCanceled = try c.decodeIfPresent(Bool.self, forKey: .isCanceled) ?? false
        isCall = try c.decodeIfPresent(Bool.self, forKey: .isCall) ?? false
        responses = try c.decodeIfPresent([EventResponse].self, forKey: .responses) ?? []
        myResponse = try c.decodeIfPresent(String.self, forKey: .myResponse) ?? ""
    }

    /// Memberwise initializer for mock/local construction.
    init(name: String, description: String = "", startTS: Int64 = 0, endTS: Int64 = 0,
         joinLink: String = "", latitude: Double = 0, longitude: Double = 0,
         locationName: String = "", isCanceled: Bool = false, isCall: Bool = false,
         responses: [EventResponse] = [], myResponse: String = "") {
        self.name = name
        self.description = description
        self.startTS = startTS
        self.endTS = endTS
        self.joinLink = joinLink
        self.latitude = latitude
        self.longitude = longitude
        self.locationName = locationName
        self.isCanceled = isCanceled
        self.isCall = isCall
        self.responses = responses
        self.myResponse = myResponse
    }

    var startDate: Date? { startTS > 0 ? Date(timeIntervalSince1970: TimeInterval(startTS) / 1000) : nil }
    var endDate: Date? { endTS > 0 ? Date(timeIntervalSince1970: TimeInterval(endTS) / 1000) : nil }
    var hasLocation: Bool { latitude != 0 || longitude != 0 }

    /// Count of RSVPs for a given response string.
    func count(of response: String) -> Int { responses.filter { $0.response == response }.count }
}

/// One member's RSVP to an event.
struct EventResponse: Codable, Equatable {
    var responderJID: String
    var responderName: String = ""
    var response: String   // "going" | "maybe" | "not_going"
    var ts: Int64 = 0

    enum CodingKeys: String, CodingKey {
        case responderJID = "responder_jid"
        case responderName = "responder_name"
        case response
        case ts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        responderJID = try c.decodeIfPresent(String.self, forKey: .responderJID) ?? ""
        responderName = try c.decodeIfPresent(String.self, forKey: .responderName) ?? ""
        response = try c.decodeIfPresent(String.self, forKey: .response) ?? ""
        ts = try c.decodeIfPresent(Int64.self, forKey: .ts) ?? 0
    }

    init(responderJID: String, responderName: String = "", response: String, ts: Int64 = 0) {
        self.responderJID = responderJID
        self.responderName = responderName
        self.response = response
        self.ts = ts
    }
}

/// Health payload from GET /api/health.
struct HealthStatus: Codable {
    let ok: Bool
    let authenticated: Bool
    let jid: String
    let authState: String

    enum CodingKeys: String, CodingKey {
        case ok, authenticated, jid
        case authState = "auth_state"
    }
}

// MARK: - Event stream
//
// The /api/events NDJSON stream emits objects of shape {"type": "...", "data": {...}}.
// We decode the envelope's `type`, then branch on the raw data dictionary.

/// A decoded engine event from the NDJSON stream.
enum EngineEvent {
    case qr(code: String)
    case auth(state: String)
    case message(Message)
    case chatsUpdated
    case sync(phase: String, count: Int, total: Int)
    case ping
    case unknown(type: String)

    /// Parse one NDJSON line into an EngineEvent. Returns nil for blank lines.
    static func parse(line: String) -> EngineEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return nil }

        let payload = obj["data"] as? [String: Any]
        switch type {
        case "qr":
            if let code = payload?["code"] as? String { return .qr(code: code) }
            return .unknown(type: type)
        case "auth":
            if let state = payload?["state"] as? String { return .auth(state: state) }
            return .unknown(type: type)
        case "message":
            if let payload,
               let msgData = try? JSONSerialization.data(withJSONObject: payload),
               let msg = try? JSONDecoder().decode(Message.self, from: msgData) {
                return .message(msg)
            }
            return .unknown(type: type)
        case "chats_updated", "history":
            return .chatsUpdated
        case "sync":
            let phase = payload?["phase"] as? String ?? "progress"
            let count = (payload?["count"] as? NSNumber)?.intValue ?? 0
            let total = (payload?["total"] as? NSNumber)?.intValue ?? 0
            return .sync(phase: phase, count: count, total: total)
        case "ping":
            return .ping
        default:
            return .unknown(type: type)
        }
    }
}
