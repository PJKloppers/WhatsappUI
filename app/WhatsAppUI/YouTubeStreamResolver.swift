import Foundation
import YouTubeKit

enum YouTubeStreamError: Error {
    /// YouTubeKit returned no progressive (muxed audio+video) stream we can hand
    /// to a single AVPlayer.
    case noPlayableStream
    /// The oEmbed metadata request failed or returned an unexpected shape.
    case noMetadata
}

/// Lightweight video metadata for the card header.
struct YouTubeMetadata: Equatable {
    let title: String
    let author: String
}

/// Resolves a YouTube video ID to a directly-streamable URL using YouTubeKit.
///
/// `AVPlayer` plays a single URL, so we need a *progressive* stream — one file
/// carrying both audio and video. YouTube's higher-resolution formats are
/// video-only DASH that would require on-device muxing, so progressive tops out
/// around 720p; that's fine for an inline chat bubble. The resolved URLs are
/// short-lived and tied to the requesting IP, so resolution happens lazily at
/// play time and the cache is only meant to survive a single session.
actor YouTubeStreamResolver {
    static let shared = YouTubeStreamResolver()

    private var cache: [String: URL] = [:]
    private var metaCache: [String: YouTubeMetadata] = [:]

    /// Title and author for `videoID` via YouTube's public **oEmbed** endpoint — no
    /// API key, no Google Cloud. Cached for the session.
    func metadata(for videoID: String) async throws -> YouTubeMetadata {
        if let cached = metaCache[videoID] { return cached }
        guard let url = URL(string:
            "https://www.youtube.com/oembed?format=json&url=https://www.youtube.com/watch?v=\(videoID)")
        else { throw YouTubeStreamError.noMetadata }

        let (data, _) = try await URLSession.shared.data(from: url)
        guard let decoded = try? JSONDecoder().decode(OEmbedResponse.self, from: data) else {
            throw YouTubeStreamError.noMetadata
        }
        let meta = YouTubeMetadata(title: decoded.title, author: decoded.author_name ?? "")
        metaCache[videoID] = meta
        return meta
    }

    /// The subset of the oEmbed payload we use.
    private struct OEmbedResponse: Decodable {
        let title: String
        let author_name: String?
    }

    /// Best progressive stream URL for `videoID`. Throws on extraction failure or
    /// when no muxed stream is available.
    func streamURL(for videoID: String) async throws -> URL {
        if let cached = cache[videoID] { return cached }

        let video = YouTube(videoID: videoID)
        let streams = try await video.streams

        // Prefer a muxed MP4 (most compatible with AVPlayer); fall back to any
        // muxed stream if no MP4 progressive format is offered.
        let stream = streams
            .filter { $0.includesVideoAndAudioTrack && $0.fileExtension == .mp4 }
            .highestResolutionStream()
            ?? streams
                .filter { $0.includesVideoAndAudioTrack }
                .highestResolutionStream()

        guard let stream else { throw YouTubeStreamError.noPlayableStream }

        cache[videoID] = stream.url
        return stream.url
    }
}
