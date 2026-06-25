# WhatsAppUI — native macOS WhatsApp client (SwiftUI + whatsmeow)

A native macOS WhatsApp interface built in **SwiftUI**, driving a WhatsApp engine
written in **Go on top of [whatsmeow](https://github.com/tulir/whatsmeow)**. The
Go engine is compiled as a static library and **statically linked into the
SwiftUI app**, so the whole thing ships as **one single binary** — no helper
process, no Docker, no sidecar.

The UI mirrors the WhatsApp macOS layout (icon rail · chat list · conversation)
and adopts Apple's **Liquid Glass** design language (macOS 26+).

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

## Layout

| Path | What |
| --- | --- |
| `engine/` | Go engine. Links whatsmeow + pure-Go SQLite, exposes a C ABI (`cbridge.go`). |
| `engine/build-archive.sh` | Builds `dist/libwaengine.a` + `.h` (`go build -buildmode=c-archive`). |
| `app/WhatsAppUI.xcodeproj` | Xcode project. A run-script phase builds the engine, then links it in. |
| `app/WhatsAppUI/` | SwiftUI sources, bridging header, app icon. |
| `whatsmeow/` | Upstream whatsmeow clone (patched; compiled into the engine via a `replace` directive). |

## How the five tasks map to the code

1. **Clone whatsmeow** → `whatsmeow/` (shallow clone of `tulir/whatsmeow`).
2. **Type interfaces** → studied `client.go`, `send.go`, `qrchan.go`,
   `store/sqlstore`, `types/events`. The Go `Chat`/`Message` structs in
   `engine/store.go` and their Swift `Codable` mirrors in `app/.../Models.swift`
   are the shared contract.
3. **Mock interface + mock data** → `app/.../MockData.swift` reproduces the
   reference screenshot; run with `WA_MOCK=1` to use it with no WhatsApp session.
4. **Authentication** → whatsmeow's `GetQRChannel`. The engine emits a `qr`
   event with the live linked-device payload; `QRAuthView` renders it with
   `CIQRCodeGenerator`. `success`/`connected` events flip the UI to the chat list.
5. **Auth + SQLite wired** → `NewEngine` opens a single SQLite file via
   `modernc.org/sqlite` and hands it to whatsmeow's `sqlstore` (dialect
   `sqlite3`). Session tables (`whatsmeow_*`) and app tables (`app_chats`,
   `app_messages`) live side by side. Messages and history sync are persisted by
   the engine's event handlers.

## Engine C ABI (`engine/cbridge.go`)

| Function | Purpose |
| --- | --- |
| `WAEngineStart(dbPath)` | Open store, start whatsmeow, begin QR/connect. |
| `WAEngineNextEvent()` | **Blocks** for the next event (qr/auth/message/chats_updated) as JSON. |
| `WAEngineChats()` / `WAEngineMessages(jid, limit)` | Read the local store. |
| `WAEngineSend(to, text)` | Send a text message. |
| `WAEngineHealth()` / `WAEngineMarkRead(jid)` / `WAEngineLogout()` | Status & state. |
| `WAEngineFree(ptr)` | Free a returned C string. |

Strings cross as UTF-8 JSON; Swift decodes them into the `Codable` models. The
Swift event thread loops on the blocking `WAEngineNextEvent` and bridges into an
`AsyncStream`.

## Build & run

Prerequisites: **Xcode 26+**, **Go 1.25+** (`brew install go`). `librsvg`
(`brew install librsvg`) only if you want to regenerate the app icon.

```bash
# Build (the Xcode run-script phase compiles the Go c-archive automatically)
cd app
xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build

# Run the real client (shows QR → scan with WhatsApp ▸ Linked devices)
open ~/Library/Developer/Xcode/DerivedData/WhatsAppUI-*/Build/Products/Debug/WhatsAppUI.app

# Or run the mock UI (no WhatsApp session, fixtures from the screenshot)
WA_MOCK=1 .../WhatsAppUI.app/Contents/MacOS/WhatsAppUI
```

Or just open `app/WhatsAppUI.xcodeproj` in Xcode and press Run.

The SQLite store lives at
`~/Library/Application Support/WhatsAppUI/wa.db`.

## Liquid Glass

Glass is applied to the floating navigation layer only — the icon rail, search
field, filter chips, conversation-header controls and the composer — via
`.liquidGlass(...)` and `GlassContainer` in `GlassSupport.swift`, which use
`glassEffect` / `GlassEffectContainer` on macOS 26+ and fall back to
`.ultraThinMaterial` otherwise. Message bubbles and rows stay on the content
layer (no glass-on-glass).

## Regenerating the app icon

```bash
cd app/WhatsAppUI/Icon
rsvg-convert -w 1024 -h 1024 icon.svg -o icon-1024.png
for s in 16 32 64 128 256 512 1024; do \
  sips -z $s $s icon-1024.png --out ../Assets.xcassets/AppIcon.appiconset/icon_$s.png; done
```

## Notes / limits

- History is best-effort (whatsmeow only stores what WhatsApp Web pushes).
- Images and stickers are downloaded and rendered inline (cached under
  `~/Library/Application Support/WhatsAppUI/media`); other media (video/audio/doc)
  is still classified but not downloaded. Older history media whose WhatsApp URL
  has expired can't be fetched and stays a placeholder.
- This is a third-party client using the WhatsApp Web protocol via whatsmeow; not
  affiliated with WhatsApp.
