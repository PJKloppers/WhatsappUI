import Foundation

/// An Apple Music link found in message text. Apple Music links arrive as
/// ordinary text messages (no media type), so detection is purely textual —
/// mirroring `YouTubeLink`.
struct AppleMusicLink: Equatable {
    enum Kind: Equatable { case song, album }
    let kind: Kind
    /// Catalog id of the song (when `?i=` is present) or of the album.
    let id: String
    /// Storefront segment, e.g. "za", "us".
    let storefront: String
    /// The original URL, used for the "Open in Apple Music" action.
    let url: URL
    /// Album id from the URL path (the `/album/.../{id}` segment), used to fetch
    /// the album's motion artwork. Nil for `/song/...` links, which carry no
    /// album id in the URL.
    let albumID: String?

    // music.apple.com/{storefront}/{album|song}/{slug}/{id}[?i={trackID}]
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"(?:https?://)?music\.apple\.com/([a-z]{2})/(album|song)/[^\s]+"#,
        options: [.caseInsensitive]
    )
    private static let trackRegex = try! NSRegularExpression(pattern: #"[?&]i=(\d+)"#)
    private static let pathIDRegex = try! NSRegularExpression(pattern: #"/(\d+)(?:[/?#]|$)"#)

    /// The first Apple Music link in `text`, or nil. A `?i=` param selects a
    /// specific song inside an album link, so that becomes a `.song`.
    static func first(in text: String) -> AppleMusicLink? {
        let full = NSRange(text.startIndex..., in: text)
        guard let m = Self.urlRegex.firstMatch(in: text, range: full),
              let urlR = Range(m.range, in: text),
              let storeR = Range(m.range(at: 1), in: text),
              let typeR = Range(m.range(at: 2), in: text)
        else { return nil }

        // Trim trailing punctuation that commonly follows a pasted URL.
        var urlString = String(text[urlR])
        while let last = urlString.last, ".,;:!?)]}>\"'".contains(last) {
            urlString.removeLast()
        }
        if !urlString.lowercased().hasPrefix("http") { urlString = "https://" + urlString }
        guard let url = URL(string: urlString) else { return nil }

        let storefront = String(text[storeR]).lowercased()
        let pathType = String(text[typeR]).lowercased()
        let pathID = Self.firstGroup(Self.pathIDRegex, in: urlString)
        // The path id is the album id for `/album/...` links (the song, if any, is
        // in the ?i= param).
        let albumID = pathType == "album" ? pathID : nil

        // A ?i= track selector wins — it points at a specific song.
        if let trackID = Self.firstGroup(Self.trackRegex, in: urlString) {
            return AppleMusicLink(kind: .song, id: trackID, storefront: storefront, url: url, albumID: albumID)
        }
        guard let pathID else { return nil }
        return AppleMusicLink(kind: pathType == "song" ? .song : .album,
                              id: pathID, storefront: storefront, url: url, albumID: albumID)
    }

    /// `text` with the first Apple Music URL removed and whitespace tidied. Used
    /// to show the surrounding caption when the link is embedded in other text —
    /// the card replaces the link, like a rich-link unfurl. Returns an empty
    /// string for a link-only message.
    static func strippingLink(from text: String) -> String {
        let full = NSRange(text.startIndex..., in: text)
        guard let m = urlRegex.firstMatch(in: text, range: full),
              let r = Range(m.range, in: text) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var stripped = text
        stripped.removeSubrange(r)
        // Collapse any whitespace run (incl. newlines, e.g. a link on its own
        // line) left by the removed URL into a single space.
        let collapsed = stripped.replacingOccurrences(
            of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstGroup(_ re: NSRegularExpression, in s: String) -> String? {
        let r = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: r), m.numberOfRanges > 1,
              let g = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[g])
    }
}
