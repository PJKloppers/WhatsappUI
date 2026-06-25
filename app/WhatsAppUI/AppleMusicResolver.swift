import Foundation
import MusicKit

/// Display + playback metadata for one Apple Music item.
struct AppleMusicMetadata: Equatable {
    let title: String
    let artist: String
    let albumTitle: String
    let artworkURL: URL?
    let previewURL: URL?
    let kind: AppleMusicLink.Kind
}

enum AppleMusicResolverError: Error { case notFound }

/// Resolves Apple Music catalog metadata. Tries MusicKit first (full fidelity,
/// and the path that enables full-track playback) but falls back to the public
/// iTunes Lookup API when MusicKit has no developer token — i.e. when the
/// MusicKit capability isn't enabled for the App ID. The fallback needs no
/// entitlement or auth, so the card still resolves artwork + a preview URL.
/// Catalog ids are global; the link's storefront drives the iTunes `country`.
actor AppleMusicResolver {
    static let shared = AppleMusicResolver()
    private var cache: [String: AppleMusicMetadata] = [:]

    func metadata(for link: AppleMusicLink) async throws -> AppleMusicMetadata {
        if let hit = cache[link.id] { return hit }
        let meta: AppleMusicMetadata
        do {
            meta = try await musicKitMetadata(for: link)
        } catch {
            // MusicKit unavailable (no developer token / capability) — fall back
            // to the public iTunes Lookup API so the card still shows artwork.
            meta = try await itunesMetadata(for: link)
        }
        cache[link.id] = meta
        return meta
    }

    // MARK: MusicKit (primary)

    private func musicKitMetadata(for link: AppleMusicLink) async throws -> AppleMusicMetadata {
        switch link.kind {
        case .song:
            let req = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(link.id))
            guard let song = try await req.response().items.first else { throw AppleMusicResolverError.notFound }
            return AppleMusicMetadata(
                title: song.title,
                artist: song.artistName,
                albumTitle: song.albumTitle ?? "",
                artworkURL: song.artwork?.url(width: 600, height: 600),
                previewURL: song.previewAssets?.first?.url,
                kind: .song)
        case .album:
            let req = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(link.id))
            guard let album = try await req.response().items.first else { throw AppleMusicResolverError.notFound }
            let detailed = try await album.with([.tracks])
            var previewURL: URL? = nil
            if case let .song(first)? = detailed.tracks?.first { previewURL = first.previewAssets?.first?.url }
            return AppleMusicMetadata(
                title: album.title,
                artist: album.artistName,
                albumTitle: album.title,
                artworkURL: album.artwork?.url(width: 600, height: 600),
                previewURL: previewURL,
                kind: .album)
        }
    }

    // MARK: iTunes Lookup API (fallback, no auth)

    private struct ITunesResult: Decodable {
        let wrapperType: String?
        let trackName: String?
        let collectionName: String?
        let artistName: String?
        let artworkUrl100: String?
        let previewUrl: String?
    }
    private struct ITunesResponse: Decodable { let results: [ITunesResult] }

    private func itunesMetadata(for link: AppleMusicLink) async throws -> AppleMusicMetadata {
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")!
        comps.queryItems = [
            URLQueryItem(name: "id", value: link.id),
            URLQueryItem(name: "country", value: link.storefront),
            // entity=song so an album lookup also returns its tracks (for a preview).
            URLQueryItem(name: "entity", value: "song"),
        ]
        guard let url = comps.url else { throw AppleMusicResolverError.notFound }
        let (data, _) = try await URLSession.shared.data(from: url)
        let results = try JSONDecoder().decode(ITunesResponse.self, from: data).results
        guard !results.isEmpty else { throw AppleMusicResolverError.notFound }

        let collection = results.first { $0.wrapperType == "collection" }
        let track = results.first { $0.wrapperType == "track" }
        let primary = results[0]

        // Upscale the 100px thumbnail Apple returns to a crisp card image.
        let artwork = (collection?.artworkUrl100 ?? track?.artworkUrl100 ?? primary.artworkUrl100)?
            .replacingOccurrences(of: "100x100bb", with: "600x600bb")
        let title = link.kind == .album
            ? (collection?.collectionName ?? primary.collectionName ?? "")
            : (track?.trackName ?? primary.trackName ?? "")
        let artist = primary.artistName ?? track?.artistName ?? collection?.artistName ?? ""
        let album = collection?.collectionName ?? primary.collectionName ?? title

        return AppleMusicMetadata(
            title: title,
            artist: artist,
            albumTitle: album,
            artworkURL: artwork.flatMap { URL(string: $0) },
            previewURL: (track?.previewUrl ?? primary.previewUrl).flatMap { URL(string: $0) },
            kind: link.kind)
    }

    // MARK: Motion artwork (animated cover, MusicKit-only)

    private struct AMAlbumsResponse: Decodable { let data: [AMAlbum] }
    private struct AMAlbum: Decodable { let attributes: AMAttributes? }
    private struct AMAttributes: Decodable { let editorialVideo: AMEditorialVideo? }
    private struct AMEditorialVideo: Decodable {
        let motionDetailSquare: AMVideoAsset?
        let motionDetailTall: AMVideoAsset?
        let motionSquareVideo1x1: AMVideoAsset?
        let motionTallVideo3x4: AMVideoAsset?
    }
    private struct AMVideoAsset: Decodable { let video: String? }

    /// The album's animated cover (an HLS `.m3u8` loop), if Apple publishes one.
    /// Sourced from the Apple Music catalog API's `editorialVideo` attribute via
    /// `MusicDataRequest`, which attaches the app's developer token — so this
    /// only resolves when the MusicKit capability is enabled (it returns nil, and
    /// the card keeps its static image, otherwise). Prefers a tall 3:4 loop to
    /// match the portrait card.
    func motionArtworkURL(for link: AppleMusicLink) async -> URL? {
        guard let albumID = link.albumID else { return nil }
        let path = "https://api.music.apple.com/v1/catalog/\(link.storefront)/albums/\(albumID)?extend=editorialVideo"
        guard let url = URL(string: path) else { return nil }
        do {
            let request = MusicDataRequest(urlRequest: URLRequest(url: url))
            let response = try await request.response()
            let decoded = try JSONDecoder().decode(AMAlbumsResponse.self, from: response.data)
            guard let video = decoded.data.first?.attributes?.editorialVideo else { return nil }
            let str = video.motionTallVideo3x4?.video
                ?? video.motionDetailTall?.video
                ?? video.motionSquareVideo1x1?.video
                ?? video.motionDetailSquare?.video
            return str.flatMap { URL(string: $0) }
        } catch {
            return nil
        }
    }
}
