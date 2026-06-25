# Drag-and-drop file sending — Design

**Date:** 2026-06-25
**Status:** Approved

## Goal

Let the user drag a file from the OS (Finder) onto the open conversation in
`ConversationView` and send it to the chat. On drop, show a preview overlay
(thumbnail/icon, filename, size, optional caption) with Send/Cancel. Images send
as image messages; every other file sends as a document.

## Current state

The engine only sends text: `WAEngineSend(to, text)` → `Engine.SendText`. There
is no media-send path. Media is downloaded on demand (`DownloadMedia`) and
cached under `<db dir>/media`; `MessageBubble` renders images
(`InlineImageView`) and documents (`FileDownloadView`) directly from a local
`message.mediaPath`. So an outgoing file only needs its bytes copied into that
cache and `mediaType`/`mediaPath` set, and the bubble renders immediately with
no download round-trip.

## Layers

### 1. Go engine — `engine.go`

`func (e *Engine) SendMedia(ctx, to, filePath, caption string) (Message, error)`:

- `resolveJID(to)`, `os.ReadFile(filePath)`.
- Detect MIME: `mime.TypeByExtension(ext)` with `http.DetectContentType` fallback.
- If MIME starts with `image/`:
  - `resp := e.client.Upload(ctx, data, whatsmeow.MediaImage)`
  - `waE2E.ImageMessage{Caption, Mimetype, URL, DirectPath, MediaKey,
    FileEncSHA256, FileSHA256, FileLength}`
  - `mediaType = "image"`
- Else:
  - `resp := e.client.Upload(ctx, data, whatsmeow.MediaDocument)`
  - `waE2E.DocumentMessage{FileName: filepath.Base, Mimetype, Caption, URL,
    DirectPath, MediaKey, FileEncSHA256, FileSHA256, FileLength}`
  - `mediaType = "document"`
- `e.client.SendMessage(ctx, jid, msg)`.
- Copy the source bytes into the media cache using the same path convention as
  `mediaFilePath` (documents under a per-message folder keyed by original
  filename; images under `<chat>_<id>.<ext>`), set `MediaPath`.
- Build `Message{ChatJID, ID, SenderJID, FromMe:true, Text:caption, MediaType,
  MediaPath, TS}`, marshal the sent `waE2E.Message` as `media_meta` so later
  re-download works, `upsertMessage`, `hub.Broadcast`. Return the `Message`.

### 2. C bridge — `cbridge.go`

`//export WAEngineSendMedia`
`func WAEngineSendMedia(to, filePath, caption *C.char) *C.char` → `{"message":{…}}`
or `{"error":"…"}`, mirroring `WAEngineSend`.

### 3. Rebuild — `build-archive.sh`

Run to regenerate `dist/libwaengine.a` and `dist/libwaengine.h` (new export
appears in the header, picked up via the bridging header).

### 4. Swift bridge — `EngineBridge.swift`

`func sendMedia(to:filePath:caption:) throws -> Message` — same JSON unwrap as
`send(to:text:)`.

### 5. AppState — `AppState.swift`

`func sendFile(_ url: URL, caption: String, to chatID: String)`:
- **live:** `Task.detached { engine.sendMedia(...) }` → `ingest` on main.
- **mock:** synthesize `Message` with `mediaType` (image/document) +
  `mediaPath = url.path` so it renders without network (also the UI test path).

### 6. ConversationView — `ConversationView.swift`

- `.dropDestination(for: URL.self)` over the message area; drives a drag-over
  highlight and captures the dropped URL(s), taking the **first** (single-file
  v1).
- `FileDropPreview` overlay: image thumbnail or system file icon + filename +
  formatted size, caption `TextField`, Send/Cancel. Send → `state.sendFile(...)`
  then dismiss.

## Scope (YAGNI)

- Single file per drop. Multi-file deferred.
- No client-side size cap — surface WhatsApp's error if it rejects.

## Testing

- **Mock mode** drives the full drop → overlay → bubble UI with no network — the
  primary automated/manual check.
- **Live send** verified manually; the whatsmeow client can't send without a
  real connection, so the Go path is exercised by hand.

## Notes

- This tree is not a git repository, so the spec and code changes are not
  committed.
