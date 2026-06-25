# Inline YouTube playback in chat bubbles — design

**Date:** 2026-06-25
**Status:** Approved (verbal: "build")
**Platform:** macOS 26 SwiftUI app (`WhatsAppUI`)

## Goal

When a chat message contains a YouTube link, the bubble should render like a
sent video (thumbnail + play button) and, on tap, **stream the actual video
directly into `AVPlayer`/QuickTime** so it looks and behaves identically to a
native WhatsApp video message. The video is **streamed, never downloaded** to
disk. A pop-out button opens the same stream in a larger floating window.

## Decisions (from brainstorming)

- **Native AVPlayer look** over watch-history. Feeding YouTube into `AVPlayer`
  requires a direct stream URL, which only exists via extraction; an extracted
  stream has no signed-in session, so **watch history is intentionally dropped**.
- **Extraction engine:** pure-Swift **YouTubeKit** (SPM, `alexeichhorn/YouTubeKit`,
  0.4.8+). No external binary, no API keys, no Google Cloud.
- **Stream, don't download:** the resolved remote URL is handed straight to
  `AVPlayer`, which streams it.
- **Surface:** inline in the bubble (looks like a video) + pop-out window option.

## Known limitations (accepted)

- **Quality cap ~720p.** A single `AVPlayer` URL needs a *progressive* (muxed
  audio+video) stream; YouTube's higher-res formats are video-only DASH that
  would require on-device muxing. We pick the highest-resolution progressive MP4.
- **Reliability.** Extraction is reverse-engineering and against YouTube ToS; it
  breaks occasionally when YouTube changes. On failure the bubble shows an error
  with an "Open in YouTube" fallback rather than a dead player.

## Components

1. **`YouTubeLink`** (`YouTubeLink.swift`) — `firstID(in:) -> String?` extracts the
   11-char video ID from `youtu.be/ID`, `watch?v=ID`, `/shorts/ID`, `/embed/ID`,
   `/live/ID`, `/v/ID`. Pure value type, no dependencies.
2. **`YouTubeStreamResolver`** (`YouTubeStreamResolver.swift`) — an `actor` over
   YouTubeKit: `streamURL(for:) async throws -> URL`, resolving the best
   progressive MP4 lazily at play time, with a small in-session cache (URLs are
   short-lived and IP-bound).
3. **`YouTubeVideoView`** (`YouTubeVideoView.swift`) — the bubble. Poster state:
   YouTube thumbnail + red play button + a pop-out button on hover. Tap →
   resolving spinner → plays inline via the shared `VideoPlayerSurface`. Failure →
   error + "Open in YouTube". Pop-out → floating `AVPlayerView` window.
4. **Shared player chrome** — `VideoPlayerSurface`/`VideoPlaybackController` from
   `VideoMessageView.swift` are reused. Small refactor: make `VideoPlayerSurface`
   non-private and add an optional `dragURL` (file-drag only applies to on-disk
   native videos, not streamed YouTube).
5. **`MessageBubble` integration** — compute `YouTubeLink.firstID(in: message.text)`;
   if non-nil, render `YouTubeVideoView` at the top of the bubble (treated as
   `floatsTransparent`) and keep the link text below as a caption. No `Message`
   model changes — detection is purely from existing text.

## Project wiring

- Add the YouTubeKit SPM package to `project.pbxproj` (remote ref + product
  dependency + Frameworks link).
- Register the three new Swift files (no synchronized groups in this project).
- App is **not sandboxed** (`ENABLE_HARDENED_RUNTIME = NO`, no entitlements file),
  so network access needs no entitlement changes.
