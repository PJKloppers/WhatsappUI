# Apple Music feature — SDD progress ledger

Plan: `docs/superpowers/plans/2026-06-25-apple-music-inline-playback.md`
Note: repo is NOT under git — tasks gate on a successful `xcodebuild` build instead of a commit.

- [x] Task 1: AppleMusicLink detector (TDD via swiftc) + register in pbxproj — DONE. 11/11 swiftc tests pass, BUILD SUCCEEDED. Added strippingLink() for inline-unfurl. Review: spec PASSED, quality Approved (minor newline-collapse fix applied directly).
- [x] Task 2: AppleMusicResolver (MusicKit metadata) — DONE. BUILD SUCCEEDED, no MusicKit drift. Review: spec Passed, quality Approved (one harmless Minor note, no fix).
- [x] Task 3: Playback controller + coordinator + Now Playing — DONE. BUILD SUCCEEDED. Review: spec PASS, quality Approved. Applied fixes: F1 split MusicSubscription.current (dead-catch warning gone), F3 stop() now pauses ApplicationMusicPlayer on full-track path (single-active-card), F4 media-key play re-syncs coordinator+NowPlaying, plus cleaned a Swift-6 captured-self warning + var→let. Rebuilt clean.
- [x] Task 4: AppleMusicView card — DONE (agent died mid-run after writing the file; I finished pbxproj registration + build). Matches plan verbatim, BUILD SUCCEEDED. Review: spec PASS, quality Approved. New pbxproj ids: ABCDE1/2...0403.
      DEFERRED Task-4 Minors (apply after Task 5, before final review):
        M1) AppleMusicView.swift averageColor runs CIContext render on main actor — move it inside fetchImage's Task.detached.
        M2) cardWidth/cardHeight/applePink should be `static let`, not instance `let`.
        M3) failedCard has no `.contextMenu { openButton }` — right-click dead on failed state.
- [x] Task 5: MessageBubble integration — DONE. BUILD SUCCEEDED, clean. Verified: appleMusic/isAppleMusicOnly/captionText added, floatsTransparent updated, AppleMusicView rendered after YouTube block, caption branch uses captionText (URL-stripped unfurl). YouTube + plain-text behavior preserved.
- Task 4 Minors: M1 (averageColor off-main via loadArtwork) + M3 (failedCard contextMenu) APPLIED, rebuilt clean. M2 (static let micro-opt) intentionally skipped — negligible, optimizer-eliminable, would add Self. churn.
- [x] Task 6: Manual verification — app built + launched. Cards render in chat with REAL album art (verified via screenshot): "HIDE AWAY (Alan Walker Remix)", "WHERE IS MY HUSBAND"/RAYE, "PRIVILEGE"/Abbie Gamboa — artwork + title + artist +  Music lockup + red play button, matching the inspiration.

## Final whole-branch review + post-launch fixes
- Final review verdict was NOT READY due to C1 (scroll-away lifecycle leak). Fixes applied:
  - C1: AppleMusicView `.onDisappear { controller?.stopIfPlaying() }`; stop() now does ownership-guarded teardown (pauses ApplicationMusicPlayer only if owning, clears Now Playing info + removes remote-command targets).
  - C3: nowPlayingID is claimed only when a path actually starts (moved out of play() top into playFullTrack success / playPreview start).
- USER-REPORTED: card showed `.failed` (no MusicKit entitlement). FIX: added iTunes Lookup API fallback in AppleMusicResolver (public, no auth) → artwork + preview resolve without the MusicKit capability. MusicKit stays primary for full-track playback. Rebuilt clean, relaunched, artwork confirmed.
- Remaining (follow-ups, non-blocking): M1 stacked YouTube+AppleMusic cards in one message (rare); M2 regex recompute per render (mirrors YouTube); enable MusicKit capability in Apple Developer portal for full-track playback.

## Post-launch UI iterations (user-driven, all building clean)
- Card styling: artwork-forward layout confirmed; title moved to parent VStack (full width) + shrunk 17→14pt to fit more of the name; artist 13pt.
- Footer glass: " Music" lockup is a Liquid Glass capsule chip w/ border (opens Music); "Open in Apple Music" button uses .buttonStyle(.glass) with pink font/tint.
- Open action: switched from App Intents OpenURLIntent (didn't fire on macOS) to SwiftUI openURL action → reliably opens Music app. Lockup uses .highPriorityGesture to beat the card's play tap.
- Parallax: album art oversized + .scrollTransition(.interactive) drifts ±26pt with scroll phase.
- Footer actions: added copy-link glass chip (link SF symbol → NSPasteboard); context menu now has Open + Copy Link + Share (ShareLink).
- Motion artwork (animated covers): GATED behind MusicKit token. AppleMusicLink captures albumID; AppleMusicResolver.motionArtworkURL fetches editorialVideo (tall 3:4 preferred) via MusicDataRequest; card layers a muted looping HLS LoopingVideoView over the static image (shared parallax), torn down on dismantle. Dormant (nil) until the MusicKit capability is enabled — static image otherwise, no regression. Motion path not visually verified (no token).
