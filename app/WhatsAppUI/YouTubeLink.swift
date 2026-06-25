import Foundation

/// Detects a YouTube link inside free-form message text and extracts its
/// 11-character video ID. Pure value type — no network, no dependencies — so it's
/// cheap to call while rendering every bubble.
enum YouTubeLink {
    /// Matches the common YouTube URL shapes and captures the video ID:
    /// `youtu.be/ID`, `youtube.com/watch?v=ID` (with optional extra params),
    /// `/shorts/ID`, `/embed/ID`, `/live/ID`, `/v/ID`. The ID is exactly the 11
    /// URL-safe base64 characters YouTube uses.
    private static let regex = try! NSRegularExpression(
        pattern: #"(?:youtu\.be/|youtube\.com/(?:watch\?(?:[^ ]*&)?v=|shorts/|embed/|live/|v/))([A-Za-z0-9_-]{11})"#,
        options: [.caseInsensitive]
    )

    /// The first YouTube video ID found in `text`, or nil if there is none.
    static func firstID(in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              let idRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[idRange])
    }

    /// The canonical watch URL for a video ID — used for the "Open in YouTube"
    /// fallback when streaming can't be resolved.
    static func watchURL(for videoID: String) -> URL? {
        URL(string: "https://www.youtube.com/watch?v=\(videoID)")
    }

    /// The default thumbnail for a video ID. `hqdefault` (480×360) always exists,
    /// unlike `maxresdefault`, so it never 404s into a blank poster.
    static func thumbnailURL(for videoID: String) -> URL? {
        URL(string: "https://img.youtube.com/vi/\(videoID)/hqdefault.jpg")
    }
}
