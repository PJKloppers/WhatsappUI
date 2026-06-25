<div align="center">

# WhatsAppUI

### A native macOS WhatsApp client — SwiftUI on top of a Go · whatsmeow engine

**One Mach-O binary. No Electron, no helper process, no sidecar.**

![Platform](https://img.shields.io/badge/platform-macOS%2026%2B-blue)
![UI](https://img.shields.io/badge/UI-SwiftUI-orange)
![Engine](https://img.shields.io/badge/engine-Go%201.25%20%2B%20whatsmeow-00ADD8)
![Design](https://img.shields.io/badge/design-Liquid%20Glass-9cf)
![Status](https://img.shields.io/badge/status-personal%20project-success)

<img src="docs/screenshots/overview.png" width="820" alt="WhatsAppUI — chat list and conversation" />

</div>

---

WhatsAppUI is a **local-first**, native macOS interface for WhatsApp. The UI is
pure **SwiftUI**; the protocol work is done by a **Go engine built on
[whatsmeow](https://github.com/tulir/whatsmeow)**, compiled to a static
`c-archive` and **linked directly into the app**. The result ships as a single
binary — the Swift side talks to Go across a small C ABI, and a local SQLite
file is the only state on disk.

> Third-party client speaking the WhatsApp multi-device (Web) protocol via
> whatsmeow. Not affiliated with, endorsed by, or sponsored by WhatsApp / Meta.

---

## Highlights

- 🪟 **Native tri-column layout** — icon rail · chat list · conversation,
  following the macOS WhatsApp shape and Apple HIG.
- ↗️ **Open in a new window** — pop any conversation (or a contact's info pane)
  out into its own standalone window for side-by-side multitasking.
- 🧊 **Liquid Glass** — the floating navigation layer (rail, search, filter
  chips, header controls, composer) uses macOS 26's `glassEffect` /
  `GlassEffectContainer`.
- 📅 **Events & RSVPs** — create and respond to WhatsApp events inline, and add
  any event straight to **Apple Calendar** (EventKit) with one tap. Powered by
  an event-response patch contributed upstream — see
  [whatsmeow dependency](#whatsmeow-dependency).
- 📍 **Location & native Apple Maps** — send a live map pin via a built-in
  **Apple Maps (MapKit)** picker; received pins render as interactive,
  native Apple Maps right in the conversation.
- 🎙️ **Voice-note sending** — tap the mic to record, transcode to Opus/Ogg
  (SwiftOGG), and send a native **PTT (push-to-talk)** voice message.
- 🎨 **Custom chat wallpaper** — set any image as the background behind a
  conversation.
- ▶️ **YouTube link extraction** — YouTube URLs in messages are detected and
  streamed **inline** via AVPlayer (no browser hop, no watch history by design).
- 🎵 **Apple Music link extraction** — Apple Music links are resolved and play
  **inline** in the conversation.
- 🎬 **Inline video + Picture-in-Picture** — videos play inline and pop out to
  system **PiP** through a shared coordinator that survives chat switches.
- 🖼️ **Images & stickers** render inline; other media is downloaded on demand.
- 📎 **Document drag & drop** — drop a file or document onto a conversation to
  send it as an attachment.
- 📄 **Document previews** — open attachments in native **Quick Look**, backed
  by native in-app preview implementations for common document types.
- 👤 **Apple Contacts integration** — names from the macOS **Contacts** app
  override WhatsApp display names (last-9-digit phone matching), so chats show
  the names you actually saved.
- 💾 **Local-first storage** — a single SQLite store under Application Support;
  no telemetry, no cloud sync.

<div align="center">

<img src="docs/screenshots/background.png" width="760" alt="Custom chat wallpaper behind a conversation" />
<br/><sub><b>Custom chat wallpaper</b> behind a conversation</sub>

<table>
<tr>
<td align="center"><img src="docs/screenshots/location.png" width="430" alt="Send Location picker" /><br/><sub><b>Send Location</b></sub></td>
<td align="center"><img src="docs/screenshots/events.png" width="220" alt="Event RSVP card" /><br/><sub><b>Events &amp; RSVPs</b></sub></td>
</tr>
</table>
<sub>Screenshots use the built-in mock fixtures (<code>WA_MOCK=1</code>) — no real conversations.</sub>
</div>

---

## Architecture

```
┌──────────────────────────────────────────────────────────────┐
│  WhatsAppUI.app  (one Mach-O binary)                           │
│                                                                │
│   SwiftUI views ──▶ AppState ──▶ EngineBridge ──┐              │
│                                                  │  C ABI       │
│                                   ┌──────────────▼───────────┐ │
│                                   │ libwaengine.a (Go)        │ │
│                                   │  whatsmeow client         │ │
│                                   │  modernc.org/sqlite store │ │
│                                   └───────────────────────────┘ │
└──────────────────────────────────────────────────────────────┘
```

| Layer            | Tech |
| ---------------- | ---- |
| UI               | SwiftUI (macOS 26+), AppKit interop, Liquid Glass (`glassEffect`) |
| Engine           | Go 1.25 + whatsmeow, compiled `-buildmode=c-archive` and statically linked |
| Bridge           | Small C ABI (`engine/cbridge.go`); UTF-8 JSON across the boundary, decoded into Swift `Codable` models |
| Storage          | `modernc.org/sqlite` (pure-Go); whatsmeow session tables + app tables in one file |
| Media            | AVFoundation, MapKit, PiP via a shared coordinator, SwiftOGG for voice notes |

### Engine C ABI (`engine/cbridge.go`)

| Function | Purpose |
| --- | --- |
| `WAEngineStart(dbPath)` | Open store, start whatsmeow, begin QR / connect. |
| `WAEngineNextEvent()` | **Blocks** for the next event (qr/auth/message/chats_updated) as JSON. |
| `WAEngineChats()` / `WAEngineMessages(jid, limit)` | Read the local store. |
| `WAEngineSend(to, text)` / `WAEngineSendLocation` / `WAEngineSendVoice` | Send messages. |
| `WAEngineHealth()` / `WAEngineMarkRead(jid)` / `WAEngineLogout()` | Status & state. |
| `WAEngineFree(ptr)` | Free a returned C string. |

The Swift event thread loops on the blocking `WAEngineNextEvent` and bridges
each event into an `AsyncStream`.

---

## whatsmeow dependency

The engine builds against a **patched** whatsmeow that adds event-response
(RSVP) encrypt/decrypt helpers (`DecryptEventResponse` / `EncryptEventResponse`
/ `BuildEventResponse`). It is wired in as a **git submodule** pointing at a
fork, pinned on `main`:

- Submodule: [`PJKloppers/whatsmeow`](https://github.com/PJKloppers/whatsmeow) → tracked branch `main`
- `engine/go.mod` uses `replace go.mau.fi/whatsmeow => ../whatsmeow` so the
  patched checkout is compiled in.
- The patch is also proposed upstream as a PR to `tulir/whatsmeow`.

Because it's a submodule, **clone with `--recurse-submodules`** (or run
`git submodule update --init` after cloning).

---

## Build & run

**Prerequisites:** Xcode 26+, Go 1.25+ (`brew install go`). `librsvg`
(`brew install librsvg`) only if you want to regenerate the app icon.

```bash
# Clone with the whatsmeow submodule
git clone --recurse-submodules https://github.com/PJKloppers/WhatsappUI.git
cd WhatsappUI
# (if you cloned without --recurse-submodules)
git submodule update --init

# Build — the Xcode run-script phase compiles the Go c-archive automatically
cd app
xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build

# Run the real client (shows a QR → scan with WhatsApp ▸ Linked devices)
open ~/Library/Developer/Xcode/DerivedData/WhatsAppUI-*/Build/Products/Debug/WhatsAppUI.app
```

Or just open `app/WhatsAppUI.xcodeproj` in Xcode and press **Run**.

The SQLite store lives at `~/Library/Application Support/WhatsAppUI/wa.db`.

### Mock mode (no WhatsApp session)

Set `WA_MOCK=1` to launch the UI against `MockData` fixtures — useful for
design work and for capturing screenshots without a live account:

```bash
WA_MOCK=1 .../WhatsAppUI.app/Contents/MacOS/WhatsAppUI
```

---

## Repo layout

| Path | What |
| --- | --- |
| `app/WhatsAppUI/` | SwiftUI sources, bridging header, app icon. |
| `app/WhatsAppUI.xcodeproj` | Xcode project; a run-script phase builds + links the engine. |
| `engine/` | Go engine — links whatsmeow + pure-Go SQLite, exposes the C ABI (`cbridge.go`). |
| `engine/build-archive.sh` | Builds `dist/libwaengine.a` + `.h` (`go build -buildmode=c-archive`). |
| `whatsmeow/` | Patched whatsmeow **submodule** (compiled in via a `replace` directive). |
| `docs/` | Design specs and screenshots. |

---

## Notes & limits

- History is best-effort — whatsmeow only sees what WhatsApp Web pushes.
- Images and stickers are downloaded and cached under
  `~/Library/Application Support/WhatsAppUI/media`. Older history media whose
  WhatsApp URL has expired can't be refetched and stays a placeholder.
- Voice notes are Opus/Ogg; AVFoundation can't play that container natively, so
  playback opens externally.
- This is a personal-use client and is not affiliated with WhatsApp / Meta.
