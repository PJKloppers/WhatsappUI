# Apple Music Inline Playback Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a chat message contains an Apple Music link, render an Apple-Music-style track card that plays inline (full track if the user is subscribed, otherwise a 30-second preview), with native Now Playing and App Intents integration.

**Architecture:** Mirror the existing YouTube feature's four parts — a pure text **Detector** (`AppleMusicLink`), an async **Resolver** over MusicKit (`AppleMusicResolver`), a **Card view** (`AppleMusicView`) with a shared **playback coordinator/controller**, and a small **`MessageBubble` integration**. Audio replaces video, so Picture-in-Picture is replaced by `MPNowPlayingInfoCenter`. Opening the Music app uses the App Intents `OpenURLIntent`.

**Tech Stack:** Swift / SwiftUI / AppKit, MusicKit, MediaPlayer (`MPNowPlayingInfoCenter`/`MPRemoteCommandCenter`), AVFoundation (preview playback), AppIntents (`OpenURLIntent`).

## Global Constraints

- Platform floor: **macOS 26** (deployment target `MACOSX_DEPLOYMENT_TARGET = 26.0`).
- App is **not sandboxed** (`ENABLE_HARDENED_RUNTIME = NO`, no entitlements file) — network needs no entitlement change.
- Project uses **no synchronized file groups** (objectVersion 77): every new `.swift` file must be hand-registered in `WhatsAppUI.xcodeproj/project.pbxproj` (PBXFileReference + PBXBuildFile + group child + Sources build phase) by mirroring an existing entry such as `YouTubeVideoView.swift`.
- **No Xcode test target exists.** The pure parser is tested with a standalone `swiftc` compile; everything else is verified by a successful build + manual run.
- **Repo is not under version control** — each task ends with a green `xcodebuild` build instead of a commit.
- Scope: **song + album** links only. No playlists, radio, or music-video links.
- Detection is purely textual; **no changes to the `Message` model**.
- Build/verify command (used throughout):
  `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`
  (run from `/Users/paulkloppers/Developer/WhatsappUI/app`). If code-signing blocks the CLI build, build once in the Xcode GUI instead.

---

### Task 1: `AppleMusicLink` text detector (TDD)

**Files:**
- Create: `WhatsAppUI/AppleMusicLink.swift`
- Test (standalone, not in the Xcode project): `/Users/paulkloppers/.claude/jobs/94bb84a6/tmp/main.swift`
- Modify: `WhatsAppUI.xcodeproj/project.pbxproj` (register the new file)

**Interfaces:**
- Produces:
  - `struct AppleMusicLink: Equatable { enum Kind: Equatable { case song, album }; let kind: Kind; let id: String; let storefront: String; let url: URL }`
  - `static func first(in text: String) -> AppleMusicLink?`
  - `static func strippingLink(from text: String) -> String` — `text` with the first Apple Music URL removed and whitespace tidied (for the inline-unfurl caption).

- [ ] **Step 1: Write the failing test** (`/Users/paulkloppers/.claude/jobs/94bb84a6/tmp/main.swift`)

```swift
import Foundation

func check(_ cond: Bool, _ msg: String) {
    if cond { print("ok: \(msg)") } else { print("FAIL: \(msg)"); exit(1) }
}

// 1. Album URL with ?i= selects the song track.
let a = AppleMusicLink.first(in: "check this https://music.apple.com/za/album/bulletproof/1566840211?i=1566840213 fire")
check(a?.kind == .song && a?.id == "1566840213" && a?.storefront == "za", "album+?i -> song track id")

// 2. Second real example.
let b = AppleMusicLink.first(in: "https://music.apple.com/za/album/hide-away-alan-walker-remix/1744642624?i=1744642625")
check(b?.kind == .song && b?.id == "1744642625", "second example song id")

// 3. Bare album (no ?i=).
let c = AppleMusicLink.first(in: "https://music.apple.com/us/album/some-album/1566840211")
check(c?.kind == .album && c?.id == "1566840211" && c?.storefront == "us", "bare album -> album id")

// 4. Direct /song/ link.
let d = AppleMusicLink.first(in: "https://music.apple.com/gb/song/bulletproof/1566840213")
check(d?.kind == .song && d?.id == "1566840213", "song link -> song id")

// 5. Non-Apple-Music text returns nil.
check(AppleMusicLink.first(in: "hello https://youtube.com/watch?v=abcdefghijk") == nil, "non-apple-music -> nil")

// 6. Trailing punctuation is trimmed from the URL.
let e = AppleMusicLink.first(in: "listen: https://music.apple.com/za/album/x/1566840211?i=1566840213.")
check(e?.id == "1566840213" && e?.url.absoluteString.hasSuffix(".") == false, "trailing period trimmed")

// 7. A link embedded mid-sentence is still detected.
let f = AppleMusicLink.first(in: "omg listen to https://music.apple.com/za/album/x/1566840211?i=1566840213 right now")
check(f?.id == "1566840213", "mid-sentence link detected")

// 8. Stripping removes the URL and collapses the leftover whitespace.
check(AppleMusicLink.strippingLink(from: "omg listen to https://music.apple.com/za/album/x/1566840211?i=1566840213 right now") == "omg listen to right now",
      "strippingLink removes url + collapses whitespace")

// 9. Stripping a link-only message yields an empty string.
check(AppleMusicLink.strippingLink(from: "https://music.apple.com/za/album/x/1566840211?i=1566840213").isEmpty,
      "strippingLink of link-only -> empty")

// 10. A comma immediately after the URL is consumed by the match, not left behind.
check(AppleMusicLink.strippingLink(from: "Listen: https://music.apple.com/za/album/x/1566840211, okay?") == "Listen: okay?",
      "strippingLink: trailing comma not left dangling")

// 11. A link on its own line collapses the surrounding newlines (no double blank).
check(AppleMusicLink.strippingLink(from: "Caption\nhttps://music.apple.com/za/album/x/1566840211\nMore text") == "Caption More text",
      "strippingLink: newline-wrapped link collapses cleanly")

print("ALL PASS")
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swiftc WhatsAppUI/AppleMusicLink.swift /Users/paulkloppers/.claude/jobs/94bb84a6/tmp/main.swift -o /Users/paulkloppers/.claude/jobs/94bb84a6/tmp/amtest`
Expected: FAIL — `error: cannot find 'AppleMusicLink' in scope` (file does not exist yet).

- [ ] **Step 3: Write the minimal implementation** (`WhatsAppUI/AppleMusicLink.swift`)

```swift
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

        // A ?i= track selector wins — it points at a specific song.
        if let trackID = Self.firstGroup(Self.trackRegex, in: urlString) {
            return AppleMusicLink(kind: .song, id: trackID, storefront: storefront, url: url)
        }
        guard let pathID = Self.firstGroup(Self.pathIDRegex, in: urlString) else { return nil }
        return AppleMusicLink(kind: pathType == "song" ? .song : .album,
                              id: pathID, storefront: storefront, url: url)
    }

    private static func firstGroup(_ re: NSRegularExpression, in s: String) -> String? {
        let r = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: r), m.numberOfRanges > 1,
              let g = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[g])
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
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `swiftc WhatsAppUI/AppleMusicLink.swift /Users/paulkloppers/.claude/jobs/94bb84a6/tmp/main.swift -o /Users/paulkloppers/.claude/jobs/94bb84a6/tmp/amtest && /Users/paulkloppers/.claude/jobs/94bb84a6/tmp/amtest`
Expected: PASS — prints `ok:` for all six and `ALL PASS`.

- [ ] **Step 5: Register the file and build**

Add `AppleMusicLink.swift` to `WhatsAppUI.xcodeproj/project.pbxproj` (PBXFileReference, PBXBuildFile, group child under the `WhatsAppUI` group, and the Sources build phase) by copying the four lines used for `YouTubeLink.swift` and substituting the new name + a fresh 24-hex object id for each of the two ids.
Run: `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`
Expected: `BUILD SUCCEEDED`.

---

### Task 2: `AppleMusicResolver` (MusicKit metadata)

**Files:**
- Create: `WhatsAppUI/AppleMusicResolver.swift`
- Modify: `WhatsAppUI.xcodeproj/project.pbxproj` (register the new file)

**Interfaces:**
- Consumes: `AppleMusicLink` (Task 1).
- Produces:
  - `struct AppleMusicMetadata: Equatable { let title: String; let artist: String; let albumTitle: String; let artworkURL: URL?; let previewURL: URL?; let kind: AppleMusicLink.Kind }`
  - `actor AppleMusicResolver { static let shared: AppleMusicResolver; func metadata(for link: AppleMusicLink) async throws -> AppleMusicMetadata }`

- [ ] **Step 1: Write the implementation** (`WhatsAppUI/AppleMusicResolver.swift`)

```swift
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

/// Resolves Apple Music catalog metadata via MusicKit. Catalog requests use the
/// app's automatic developer token (requires the MusicKit capability on the App
/// ID) and the user's default storefront; catalog ids are global, so the link's
/// storefront is informational only.
actor AppleMusicResolver {
    static let shared = AppleMusicResolver()
    private var cache: [String: AppleMusicMetadata] = [:]

    func metadata(for link: AppleMusicLink) async throws -> AppleMusicMetadata {
        if let hit = cache[link.id] { return hit }
        let meta: AppleMusicMetadata
        switch link.kind {
        case .song:
            let req = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(link.id))
            guard let song = try await req.response().items.first else { throw AppleMusicResolverError.notFound }
            meta = AppleMusicMetadata(
                title: song.title,
                artist: song.artistName,
                albumTitle: song.albumTitle ?? "",
                artworkURL: song.artwork?.url(width: 300, height: 300),
                previewURL: song.previewAssets?.first?.url,
                kind: .song)
        case .album:
            let req = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(link.id))
            guard let album = try await req.response().items.first else { throw AppleMusicResolverError.notFound }
            let detailed = try await album.with([.tracks])
            var previewURL: URL? = nil
            if case let .song(first)? = detailed.tracks?.first { previewURL = first.previewAssets?.first?.url }
            meta = AppleMusicMetadata(
                title: album.title,
                artist: album.artistName,
                albumTitle: album.title,
                artworkURL: album.artwork?.url(width: 300, height: 300),
                previewURL: previewURL,
                kind: .album)
        }
        cache[link.id] = meta
        return meta
    }
}
```

- [ ] **Step 2: Register the file and build**

Register `AppleMusicResolver.swift` in `project.pbxproj` as in Task 1, Step 5.
Run: `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`
Expected: `BUILD SUCCEEDED`. (A build failure here usually means a MusicKit property name drift — check `Song.previewAssets`, `Album.with(_:)`, `Track.song` against the current SDK.)

---

### Task 3: Playback controller, coordinator & Now Playing

**Files:**
- Create: `WhatsAppUI/AppleMusicPlayback.swift`
- Modify: `WhatsAppUI.xcodeproj/project.pbxproj` (register file + add `INFOPLIST_KEY_NSAppleMusicUsageDescription` to both build configs)

**Interfaces:**
- Consumes: `AppleMusicLink` (Task 1), `AppleMusicMetadata` (Task 2).
- Produces:
  - `@MainActor final class AppleMusicCoordinator: ObservableObject { static let shared; @Published var nowPlayingID: String? }`
  - `@MainActor final class AppleMusicPlaybackController: ObservableObject { init(link:metadata:); @Published var isPlaying: Bool; func toggle() async; func stopIfPlaying() }`

- [ ] **Step 1: Add the usage-description build setting**

In `WhatsAppUI.xcodeproj/project.pbxproj`, add to **both** the Debug and Release `buildSettings` of the `WhatsAppUI` target:
```
INFOPLIST_KEY_NSAppleMusicUsageDescription = "Plays Apple Music tracks shared in your chats.";
```
(Place it beside the existing `INFOPLIST_KEY_*` entries.)

- [ ] **Step 2: Write the implementation** (`WhatsAppUI/AppleMusicPlayback.swift`)

```swift
import Foundation
import AVFoundation
import MusicKit
import MediaPlayer
import AppKit

/// Ensures only one Apple Music card is active at a time. Cards observe
/// `nowPlayingID`; when it changes away from a card, that card stops.
@MainActor
final class AppleMusicCoordinator: ObservableObject {
    static let shared = AppleMusicCoordinator()
    @Published var nowPlayingID: String?
}

/// Hybrid playback for one card: full track via `ApplicationMusicPlayer` when
/// the user is authorized + subscribed, otherwise the 30-second preview via
/// `AVPlayer` with native Now Playing integration.
@MainActor
final class AppleMusicPlaybackController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isPreview = false

    private let link: AppleMusicLink
    private let metadata: AppleMusicMetadata
    private var previewPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?

    init(link: AppleMusicLink, metadata: AppleMusicMetadata) {
        self.link = link
        self.metadata = metadata
    }

    func toggle() async { isPlaying ? pause() : await play() }

    func stopIfPlaying() { if isPlaying { stop() } }

    private func play() async {
        AppleMusicCoordinator.shared.nowPlayingID = link.id
        if await canPlayCatalog() {
            await playFullTrack()
        } else if let url = metadata.previewURL {
            playPreview(url)
        }
    }

    private func canPlayCatalog() async -> Bool {
        guard await MusicAuthorization.request() == .authorized else { return false }
        do { return try await MusicSubscription.current.canPlayCatalogContent }
        catch { return false }
    }

    private func playFullTrack() async {
        do {
            let player = ApplicationMusicPlayer.shared
            switch link.kind {
            case .song:
                let req = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(link.id))
                guard let song = try await req.response().items.first else { return }
                player.queue = [song]
            case .album:
                let req = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(link.id))
                guard let album = try await req.response().items.first else { return }
                player.queue = [album]
            }
            try await player.play()
            isPreview = false
            isPlaying = true
        } catch {
            if let url = metadata.previewURL { playPreview(url) }
        }
    }

    private func playPreview(_ url: URL) {
        let player = AVPlayer(url: url)
        previewPlayer = player
        isPreview = true
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.stop() } }
        configureNowPlaying()
        configureRemoteCommands()
        player.play()
        isPlaying = true
    }

    private func pause() {
        if isPreview { previewPlayer?.pause() } else { ApplicationMusicPlayer.shared.pause() }
        isPlaying = false
        MPNowPlayingInfoCenter.default().playbackState = .paused
    }

    private func stop() {
        previewPlayer?.pause()
        previewPlayer = nil
        isPlaying = false
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        if AppleMusicCoordinator.shared.nowPlayingID == link.id {
            AppleMusicCoordinator.shared.nowPlayingID = nil
        }
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    // MARK: Now Playing (preview path only; full track feeds the system natively)

    private func configureNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPMediaItemPropertyArtist: metadata.artist,
            MPMediaItemPropertyAlbumTitle: metadata.albumTitle,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
        guard let artURL = metadata.artworkURL else { return }
        Task.detached { [weak self] in
            guard let data = try? Data(contentsOf: artURL), let image = NSImage(data: data) else { return }
            await MainActor.run {
                guard self?.isPlaying == true else { return }
                let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
                updated[MPMediaItemPropertyArtwork] = art
                MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
            }
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.playCommand.addTarget { [weak self] _ in self?.previewPlayer?.play(); self?.isPlaying = true; return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in await self?.toggle() }; return .success }
    }
}
```

- [ ] **Step 3: Register the file and build**

Register `AppleMusicPlayback.swift` in `project.pbxproj` as in Task 1, Step 5.
Run: `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`
Expected: `BUILD SUCCEEDED`.

---

### Task 4: `AppleMusicView` card

**Files:**
- Create: `WhatsAppUI/AppleMusicView.swift`
- Modify: `WhatsAppUI.xcodeproj/project.pbxproj` (register the new file)

**Interfaces:**
- Consumes: `AppleMusicLink` (Task 1), `AppleMusicResolver`/`AppleMusicMetadata` (Task 2), `AppleMusicPlaybackController`/`AppleMusicCoordinator` (Task 3).
- Produces: `struct AppleMusicView: View { init(link: AppleMusicLink, isMe: Bool, messageID: String?, chatJID: String?) }`

- [ ] **Step 1: Write the implementation** (`WhatsAppUI/AppleMusicView.swift`)

```swift
import SwiftUI
import AppKit
import AppIntents
import CoreImage

/// Owns metadata loading and the playback controller for one card.
@MainActor
final class AppleMusicLoader: ObservableObject {
    enum Phase { case loading, ready(AppleMusicMetadata), failed }
    @Published var phase: Phase = .loading
    @Published var controller: AppleMusicPlaybackController?

    func load(_ link: AppleMusicLink) async {
        if case .ready = phase { return }
        do {
            let meta = try await AppleMusicResolver.shared.metadata(for: link)
            controller = AppleMusicPlaybackController(link: link, metadata: meta)
            phase = .ready(meta)
        } catch {
            phase = .failed
        }
    }
}

/// An Apple Music link rendered as Apple's default Music card: full-bleed
/// artwork with a bottom bar tinted by the artwork's dominant color, white
/// title/artist, the  Music lockup, and a circular red play button. The whole
/// card is the play/pause hit target; "Open in Apple Music" uses the App Intents
/// `OpenURLIntent`.
struct AppleMusicView: View {
    let link: AppleMusicLink
    var isMe: Bool = false
    var messageID: String?
    var chatJID: String?

    @StateObject private var loader = AppleMusicLoader()
    @ObservedObject private var coordinator = AppleMusicCoordinator.shared
    @State private var artwork: NSImage?
    @State private var barColor: Color = Color(white: 0.16)

    private let cardWidth: CGFloat = 280
    private let cardHeight: CGFloat = 340
    private let applePink = Color(red: 0.98, green: 0.14, blue: 0.24)

    var body: some View {
        content
            .frame(width: cardWidth)
            .task(id: link.id) {
                await loader.load(link)
                if case .ready(let meta) = loader.phase, let url = meta.artworkURL,
                   let img = await fetchImage(url) {
                    artwork = img
                    if let avg = img.averageColor { barColor = Color(nsColor: avg) }
                }
            }
            .onChange(of: coordinator.nowPlayingID) { _, id in
                if id != link.id { loader.controller?.stopIfPlaying() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch loader.phase {
        case .loading: skeleton
        case .failed: failedCard
        case .ready(let meta): card(meta)
        }
    }

    private func card(_ meta: AppleMusicMetadata) -> some View {
        ZStack(alignment: .bottom) {
            Group {
                if let artwork {
                    Image(nsImage: artwork).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.gray.opacity(0.2))
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipped()

            // Scrim that melts the artwork into the tinted bar, like Apple's card.
            LinearGradient(colors: [.clear, barColor.opacity(0.95)],
                           startPoint: .center, endPoint: .bottom)
                .frame(width: cardWidth, height: cardHeight)
                .allowsHitTesting(false)

            bottomBar(meta)
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .contentShape(Rectangle())
        .onTapGesture { Task { await loader.controller?.toggle() } }
        .contextMenu { openButton }
    }

    private func bottomBar(_ meta: AppleMusicMetadata) -> some View {
        let playing = loader.controller?.isPlaying == true
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meta.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                Text(meta.artist).font(.system(size: 15)).lineLimit(1).opacity(0.92)
                HStack(spacing: 3) {
                    Image(systemName: "apple.logo").font(.system(size: 11))
                    Text("Music").font(.system(size: 13, weight: .medium))
                }
                .opacity(0.92)
                .padding(.top, 1)
            }
            .foregroundStyle(.white)
            Spacer(minLength: 8)
            ZStack {
                Circle().fill(applePink).frame(width: 44, height: 44)
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(barColor)
    }

    private var skeleton: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.gray.opacity(0.18))
            .frame(width: cardWidth, height: cardHeight)
            .overlay(ProgressView())
    }

    private var failedCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note").font(.largeTitle).foregroundStyle(applePink)
            Text("Apple Music").font(.headline).foregroundStyle(.white)
            openButton
        }
        .frame(width: cardWidth, height: cardHeight)
        .background(LinearGradient(colors: [Color(white: 0.18), Color(white: 0.1)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// App Intents-driven open: `Button(intent:)` runs `OpenURLIntent`, which the
    /// system routes to the native Music app.
    private var openButton: some View {
        Button(intent: OpenURLIntent(link.url)) {
            Label("Open in Apple Music", systemImage: "arrow.up.forward.app")
        }
        .buttonStyle(.borderless)
    }

    private func fetchImage(_ url: URL) async -> NSImage? {
        await Task.detached(priority: .utility) {
            (try? Data(contentsOf: url)).flatMap(NSImage.init(data:))
        }.value
    }
}

extension NSImage {
    /// Average color of the artwork's lower region — used to tint the card's
    /// bottom bar so it blends with the image (CIImage origin is bottom-left, so
    /// the lower 45% sits directly behind the bar).
    var averageColor: NSColor? {
        guard let tiff = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let cg = bitmap.cgImage else { return nil }
        let ci = CIImage(cgImage: cg)
        let e = ci.extent
        let region = CGRect(x: e.origin.x, y: e.origin.y, width: e.width, height: e.height * 0.45)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(cgRect: region)
        ]), let output = filter.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        ctx.render(output, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255,
                       blue: CGFloat(px[2]) / 255, alpha: 1)
    }
}
```

- [ ] **Step 2: Register the file and build**

Register `AppleMusicView.swift` in `project.pbxproj` as in Task 1, Step 5.
Run: `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`
Expected: `BUILD SUCCEEDED`. (If `Button(intent:)` fails to resolve, confirm `import AppIntents` and that `OpenURLIntent` is available — it requires the macOS 26 SDK, which this project targets.)

---

### Task 5: Wire into `MessageBubble`

**Files:**
- Modify: `WhatsAppUI/MessageBubble.swift` (lines 17, 46-48, 56-60, 93)

**Interfaces:**
- Consumes: `AppleMusicLink` (Task 1), `AppleMusicView` (Task 4).

- [ ] **Step 1: Add the detector + link-only computed properties**

After the `youtubeID` property (around `MessageBubble.swift:17`), add:
```swift
    /// An Apple Music link found in the message text, if any. Like YouTube,
    /// these arrive as ordinary text messages, so detection is purely textual.
    private var appleMusic: AppleMusicLink? { AppleMusicLink.first(in: message.text) }

    /// True when nothing remains after removing the Apple Music URL — the message
    /// is just the link, so the card stands alone with no caption bubble.
    private var isAppleMusicOnly: Bool {
        guard appleMusic != nil else { return false }
        return AppleMusicLink.strippingLink(from: message.text).isEmpty
    }

    /// The caption to show beneath the bubble's media. For an Apple Music message
    /// the URL is stripped out so the card replaces the link (rich-link unfurl);
    /// otherwise the raw text is shown unchanged.
    private var captionText: String {
        appleMusic != nil ? AppleMusicLink.strippingLink(from: message.text) : message.text
    }
```

- [ ] **Step 2: Float the card transparently**

Change `floatsTransparent` (line 47) from:
```swift
        message.isRenderableImage || message.mediaType == "video" || message.mediaType == "location" || isYouTubeOnly || isSingleEmoji
```
to:
```swift
        message.isRenderableImage || message.mediaType == "video" || message.mediaType == "location" || isYouTubeOnly || isAppleMusicOnly || isSingleEmoji
```

- [ ] **Step 3: Render the card above the bubble**

In the `VStack` (after the `if let youtubeID { … }` block, around line 60), add:
```swift
                if let appleMusic {
                    AppleMusicView(link: appleMusic, isMe: isMe,
                                   messageID: message.id, chatJID: message.chatJID)
                }
```

- [ ] **Step 4: Show the unfurled caption (URL stripped) instead of the raw text**

Change the caption branch (around line 93) from:
```swift
            } else if !message.text.isEmpty && message.mediaType != "document" && !isYouTubeOnly {
                Text(message.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
```
to (uses `captionText`, which strips the Apple Music URL; the empty-check then handles link-only messages without a separate `isAppleMusicOnly` guard):
```swift
            } else if !captionText.isEmpty && message.mediaType != "document" && !isYouTubeOnly {
                Text(captionText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
```

- [ ] **Step 5: Build**

Run: `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`
Expected: `BUILD SUCCEEDED`.

---

### Task 6: Manual verification

**Files:** none (run the app).

- [ ] **Step 1: Launch and exercise the feature**

Build & run the app (Xcode GUI or `xcodebuild … build` then launch the product). Then verify:
- A message that is **only** `https://music.apple.com/za/album/bulletproof/1566840211?i=1566840213` shows the Apple Music card with artwork, title ("Bulletproof"), artist, and the Apple Music badge — and **no** raw-URL caption beneath it.
- A message with the link **plus** a caption shows the card floating above a normal bubble carrying the caption.
- **Clicking anywhere on the card** starts playback and the glyph flips to pause; clicking again pauses.
- The macOS **Control Center / Now Playing** shows the track (preview path) and the media keys play/pause it.
- Starting a second card **stops the first**.
- Right-click → **Open in Apple Music** launches the native Music app at the track.
- With no Apple Music authorization/subscription, playback uses the **30-second preview**; with a subscription, the **full track** plays.

- [ ] **Step 2: Record the result**

Note pass/fail per bullet. Any MusicKit failure that drops every card to the "Open in Apple Music" failed state means the **MusicKit capability is not enabled** for the App ID (see the spec's Project wiring) — enable it in the Apple Developer portal and re-test.

---

## Self-Review

- **Spec coverage:** Detector → Task 1. MusicKit metadata → Task 2. Hybrid full/preview playback + coordinator + Now Playing → Task 3. Apple-default-style card + interact-to-play + App Intents open → Task 4. `MessageBubble` float/suppress integration → Task 5. `NSAppleMusicUsageDescription` + pbxproj registration → folded into Tasks 1-4. Manual verification of subscribed/preview/link-only paths → Task 6. No uncovered spec requirement.
- **Placeholder scan:** No TBD/TODO; every code step carries full code; test code is concrete.
- **Type consistency:** `AppleMusicLink(kind:id:storefront:url:)`, `AppleMusicMetadata(title:artist:albumTitle:artworkURL:previewURL:kind:)`, `AppleMusicResolver.shared.metadata(for:)`, `AppleMusicPlaybackController(link:metadata:)` / `toggle()` / `stopIfPlaying()` / `isPlaying`, and `AppleMusicCoordinator.shared.nowPlayingID` are used identically across Tasks 1-5.
