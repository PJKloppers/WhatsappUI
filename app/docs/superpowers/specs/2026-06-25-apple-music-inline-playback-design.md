# Inline Apple Music playback in chat bubbles — design

**Date:** 2026-06-25
**Status:** Draft — pending user review
**Platform:** macOS 26 SwiftUI app (`WhatsAppUI`)

## Goal

When a chat message contains an Apple Music link, the bubble should render a
**track card styled to resemble Apple's default Music card** (prominent square
artwork + title + artist + Apple Music badge) and play the music **inline in the
chat** when the user interacts with the card. Mirrors the existing YouTube
feature's shape (Detector → Resolver → Card view → `MessageBubble` integration),
but it's **audio, not video**, so Picture-in-Picture is replaced by the native
**Now Playing** integration.

Example links (both resolve to a *song*):
- `https://music.apple.com/za/album/bulletproof/1566840211?i=1566840213`
- `https://music.apple.com/za/album/hide-away-alan-walker-remix/1744642624?i=1744642625`

## Decisions (from brainstorming)

- **Hybrid playback.** On play, if the user is authorized **and** has an active
  Apple Music subscription (`MusicSubscription.current.canPlayCatalogContent`),
  play the **full track** via `ApplicationMusicPlayer.shared`. Otherwise fall
  back to the official **30-second preview** via `AVPlayer`. Most-native with
  graceful degradation.
- **Metadata via MusicKit, with an iTunes Lookup fallback.**
  `MusicCatalogResourceRequest<Song>` / `<Album>` is the primary source (and the
  path that unlocks full-track playback). But MusicKit catalog requests throw
  without a developer token — i.e. until the MusicKit capability is enabled for
  the App ID — so the resolver falls back to the **public iTunes Lookup API**
  (`https://itunes.apple.com/lookup?id=…&country=<storefront>&entity=song`), which
  needs no auth/entitlement and returns artwork (upscaled 100→600px) + a 30-sec
  `previewUrl`. This guarantees the card resolves artwork and a playable preview
  out of the box; full tracks light up once the capability + a subscription are
  present.
- **Now Playing integration** (the audio analog of YouTube's PiP). For the
  **preview/`AVPlayer`** path we populate `MPNowPlayingInfoCenter` and wire
  `MPRemoteCommandCenter` play/pause so media keys & Control Center work. The
  full-track `ApplicationMusicPlayer` path feeds system Now Playing
  automatically, so no manual work there.
- **Card resembles Apple's default Music card** (per the supplied inspiration):
  an artwork-forward **portrait card** — large artwork filling the top, rounded
  ~16pt corners — with a **bottom bar tinted by a color sampled from the
  artwork** (e.g. green artwork → green bar). The bar carries, in white, the
  **title** (bold) over the **artist**, the ** Music** lockup (`apple.logo` +
  "Music"), and a **circular red/pink play button** (`#FA243C`) at bottom-right.
  Not a 16:9 video card and not a left-thumbnail strip.
- **Interact-to-play.** The whole card is the play/pause hit target (click
  anywhere on the element toggles playback), mirroring the YouTube poster tap —
  not a small isolated play button.
- **Open via App Intents.** The "Open in Apple Music" action uses the **App
  Intents** framework (`OpenURLIntent`) to hand the universal link to the system,
  which routes it to the native Music app — rather than a raw `NSWorkspace.open`.
- **Scope:** song + album links only. Playlists, radio, and music-video links
  are out of scope (YAGNI).
- **Inline links unfurl (better than YouTube's caption).** An Apple Music URL is
  detected whether it's the whole message or embedded mid-sentence. The card
  **replaces the URL** (rich-link unfurl, like WhatsApp/iMessage): the card
  floats above the bubble and the surrounding text shows as the caption with the
  URL **stripped out** and whitespace tidied. A link-only message (nothing left
  after stripping) shows just the floating card with no bubble.

## Known limitations (accepted)

- **Full playback is gated.** Full-length tracks require an active Apple Music
  subscription and user authorization; without either, the card plays the
  30-second preview. This is by design.
- **MusicKit setup required** (see Project wiring). Without the MusicKit
  capability the catalog request fails; the card then degrades to a `.failed`
  state with an **"Open in Apple Music"** button (opens the universal link,
  launching the native Music app).
- **One ApplicationMusicPlayer.** `ApplicationMusicPlayer.shared` is a system
  singleton — only one full-track card plays at a time; starting another stops
  the previous. A shared coordinator enforces single-active-card for previews
  too.

## Components

1. **`AppleMusicLink`** (`AppleMusicLink.swift`) — pure value type, no
   dependencies. `first(in:) -> AppleMusicLink?` parses `music.apple.com` URLs:
   ```swift
   struct AppleMusicLink { enum Kind { case song, album }
       let kind: Kind; let id: String; let storefront: String; let url: URL }
   ```
   Rules: a `?i={id}` query param means the link targets a **song** (`kind:
   .song`, `id` = the `i` value); otherwise the trailing path id is the
   **album**. Also handles `/song/{slug}/{id}` links. Captures the storefront
   segment (e.g. `za`) for the catalog request. Unit-tested against both example
   links plus `/song/…` and bare-album variants.
2. **`AppleMusicResolver`** (`AppleMusicResolver.swift`) — an `actor` over
   MusicKit: `metadata(for:) async throws -> AppleMusicMetadata`, returning
   `{ title, artist, albumTitle, artworkURL, previewURL, catalogID, kind }`.
   Artwork via `Artwork.url(width:height:)`; `previewURL` from the track's
   `previewAssets`. Small in-session cache keyed by id. For album links, resolves
   the album for the card and its first track for the preview-fallback URL.
3. **`AppleMusicView`** (`AppleMusicView.swift`) — the bubble card. State machine
   `.loading → .ready(metadata) / .failed`. Apple-default portrait layout
   (~280pt wide): full-bleed artwork with a bottom bar tinted by the artwork's
   dominant color (sampled from the loaded `NSImage`), white title/artist + the
   ` Music` lockup, and a circular `#FA243C` play/pause button at bottom-right.
   **The whole card is the play/pause hit target** — `.contentShape` + tap
   gesture toggles playback. A context-menu "Open in Apple Music" action fires an
   **App Intents `OpenURLIntent`**. `.failed` → an "Open in Apple Music" button
   using the same `OpenURLIntent`. Observes the shared coordinator to reflect
   play/pause.
4. **`AppleMusicPlaybackController`** + **`AppleMusicCoordinator`**
   (`AppleMusicPlayback.swift`) — `@MainActor ObservableObject`s. The controller
   implements the hybrid play/pause logic (subscription check → full track vs
   preview `AVPlayer`) and drives `MPNowPlayingInfoCenter` on the preview path.
   `AppleMusicCoordinator` (singleton, like `PiPCoordinator`) publishes
   `nowPlayingID` so only one card is active and starting one stops another.
5. **`MessageBubble` integration** — compute `AppleMusicLink.first(in:
   message.text)`; if non-nil, render `AppleMusicView` at the top of the `VStack`
   (added to `floatsTransparent` and the caption-suppression at
   `MessageBubble.swift:93`, alongside `isYouTubeOnly`). No `Message` model
   changes — detection is purely from existing text.

## Project wiring

- **MusicKit + MediaPlayer** are system frameworks (no SPM); linked via `import`.
- **`NSAppleMusicUsageDescription`** must be set (via `INFOPLIST_KEY_…` build
  setting in `project.pbxproj`) — required or `MusicAuthorization.request()`
  traps.
- **Enable the MusicKit capability** for the App ID in the Apple Developer portal
  so catalog requests receive an automatic developer token. (One-time, outside
  the repo. Without it the card degrades gracefully to "Open in Apple Music".)
- Register the new Swift files in `project.pbxproj` (no synchronized groups in
  this project).
- App is **not sandboxed** (`ENABLE_HARDENED_RUNTIME = NO`, no entitlements
  file), so network access needs no entitlement changes.

## Testing

- **`AppleMusicLink` parsing** is pure (Foundation only) → TDD. The project has
  **no Xcode test target**, so the parser is tested with a standalone `swiftc`
  compile of the source + a small assertion harness (red/green without touching
  the app target), covering both example links, `/song/…` links, bare-album
  links (no `?i=`), non-Apple-Music text, and trailing punctuation.
- **MusicKit / playback / Now Playing** rely on system singletons and a live
  subscription → verified manually in the running app (subscribed and
  not-subscribed paths, link-only vs captioned messages).
