# Delivery/read receipts + typing indicator — design

**Date:** 2026-06-25
**Status:** Approved (verbal: "yes write the spec and plan")
**Platform:** macOS 26 SwiftUI app (`WhatsAppUI`) + vendored Go engine (whatsmeow)

## Problem

The engine ignores two whatsmeow event types that drive core WhatsApp UX:

- **`*events.Receipt`** — delivery/read acknowledgements for messages **we sent**.
  Because they're dropped, sent bubbles show no ✓ / ✓✓ / blue-✓✓ status. Worse,
  the reciprocal is also broken: `WAEngineMarkRead` only clears the **local**
  unread badge (`clearUnread` on the DB) and never calls `client.MarkRead`, so
  our contacts **never see their blue ticks** either.
- **`*events.ChatPresence`** — the "typing…" / "recording…" signal. The engine
  never handles it, and whatsmeow only *emits* it after `SubscribePresence(jid)`,
  which we never call. So no typing indicator is possible today.

`handleEvent` (`engine/engine.go:554`) has no `case` for either; the events fall
through and are discarded.

## Decisions (from brainstorming)

- **Receipts: show + send (full).** Consume `*events.Receipt` to render ticks on
  our sent bubbles, **and** fix `MarkRead` to call `client.MarkRead` so contacts
  get blue ticks.
- **Typing subscription: open chat only.** Subscribe via `selectedChatID didSet`.
  Lightest, matches WhatsApp Web, lowest rate-limit risk.
- **Typing UI: conversation + chat-list rows.** Header subtitle + animated
  three-dot bubble in the open thread; green "typing…" replacing the preview in
  the list row.
- **Ticks: 1:1 only (v1).** Group receipts are per-participant; skipped for now —
  group bubbles simply show no tick.

## Key finding: receiving presence makes you appear online (privacy trade-off)

whatsmeow's `SubscribePresence` doc and `SendPresence` body confirm the server
only sends presence/typing updates **once you mark yourself available**
(`SendPresence(types.PresenceAvailable)`). That same call flips
`sendActiveReceipts` to 1 and broadcasts your online/last-seen state to others.
So enabling the typing indicator inherently makes **you** visible as online. We
call `SendPresence(PresenceAvailable)` once on connect and document this; a
user-facing privacy toggle is out of scope for v1 (noted as a follow-up).

## Components & data flow

### Feature A — Receipts (ticks)

**1. Engine — store (`engine/store.go`)**
- Add migration `ALTER TABLE app_messages ADD COLUMN status INTEGER NOT NULL DEFAULT 0`.
  Status: `0=sent`, `1=delivered`, `2=read`. Meaningful only for `from_me=1`.
- Go `Message` gains `Status int json:"status"`.
- `listMessages` / `listMessagesBefore` SELECT + scan the new column.
- New helper `updateMessageStatus(ctx, db, chatJID, ids []string, status int)` doing
  a **monotonic** `UPDATE app_messages SET status=? WHERE chat_jid=? AND id IN(…) AND status<?`
  (never downgrade read→delivered on a late receipt).
- New helper `unreadInboundIDs(ctx, db, chatJID) ([]id, senderJID)` returning the
  not-from-me message ids needed to send a read receipt (see A-3).

**2. Engine — consume `*events.Receipt` (`engine/engine.go`)**
- In `handleEvent`, add `case *events.Receipt`. Skip when `evt.IsGroup` (1:1 only).
- Map `evt.Type`: `ReceiptTypeDelivered ("")`→1, `ReceiptTypeRead ("read")` /
  `ReceiptTypeReadSelf ("read-self")`→2, `ReceiptTypePlayed ("played")`→2; ignore
  `sender`/`retry`.
- `updateMessageStatus(chat=evt.Chat, ids=evt.MessageIDs, status)`, then broadcast a
  new event `{"type":"receipt","data":{"chat_jid":…,"ids":[…],"status":n}}`.

**3. Engine — send read receipts (`engine/engine.go`, `engine/cbridge.go`)**
- Change `WAEngineMarkRead` so, in addition to `clearUnread`, it collects the chat's
  unread inbound ids + sender and calls
  `client.MarkRead(ctx, ids, time.Now(), chatJID, senderJID)`. No-op when there are
  no unread inbound ids. Network-backed → keep it callable off the main thread.

**4. Swift (`Models.swift`, `EngineBridge.swift`, `AppState.swift`, `MessageBubble.swift`)**
- `Message` gains `var status: Int` (decode `status`, default 0).
- New `EngineEvent.receipt(chatJID:ids:status:)` + decode case for `"receipt"`.
- `AppState` handles `.receipt` by bumping `status` (monotonic) on matching messages
  in the open conversation + refreshing if needed.
- `MessageBubble` renders a tick glyph in the existing timestamp/metadata row **only
  when `message.fromMe` and the chat is 1:1**: `0`→single `checkmark`, `1`→double
  check (gray), `2`→double check (WhatsApp blue). Group chats / inbound: no glyph.

### Feature B — Typing / recording indicator

**5. Engine — enable + subscribe (`engine/engine.go`, `engine/cbridge.go`)**
- On `*events.Connected` (and/or `PushNameSetting`), call
  `client.SendPresence(types.PresenceAvailable)` once (guard with a `sync.Once` /
  bool so reconnects don't spam). Tolerate `ErrNoPushName` by deferring to
  `PushNameSetting`.
- New export `WAEngineSubscribePresence(jid)` → `client.SubscribePresence(ctx, jid)`.

**6. Engine — consume `*events.ChatPresence` (`engine/engine.go`)**
- Add `case *events.ChatPresence`. Map `State`: `composing`→typing, `paused`→clear.
  `Media`: `audio`→"recording", else→"text". Broadcast
  `{"type":"presence","data":{"chat_jid":…,"state":"composing|paused","media":"text|audio"}}`.

**7. Swift (`Models.swift`, `EngineBridge.swift`, `AppState.swift`, plus views)**
- `EngineBridge.subscribePresence(jid:)` wrapping `WAEngineSubscribePresence`.
- New `EngineEvent.presence(chatJID:state:media:)` + decode case for `"presence"`.
- `AppState`: ephemeral `@Published var typing: [String: TypingState]` (keyed by chat
  JID; never persisted). `TypingState { isRecording: Bool }`. `.presence` with
  `composing` sets it + arms a **~10 s auto-clear timer**; `paused` clears it.
- `selectedChatID didSet` calls `engine.subscribePresence(jid:)` for the newly opened
  chat (off the main thread).
- **Conversation** (`ConversationView.swift`): header subtitle shows
  "typing…"/"recording…" when `typing[chatJID]` is set; an animated three-dot
  bubble appears at the bottom of the thread.
- **Chat-list row**: when `typing[chat.jid]` is set, replace the last-message preview
  with green "typing…"/"recording…".

*Behavioral note (documented, not a bug):* with open-chat-only subscription, the
green list "typing…" appears in practice on the **currently-open** chat's row (it's
also in the list); other rows stay quiet until opened.

## Testing

- **Go:** table test for the `Receipt.Type` → status mapping + monotonic
  `updateMessageStatus` (never downgrades); `ChatPresence` → presence-event mapping;
  `go build -buildmode=c-archive` (rebuild `libwaengine.a`).
- **Swift:** Xcode target compiles; `Message` decodes `status`; tick glyph renders
  per status in a preview.
- **Manual (riskiest paths):** send a message to a phone, watch ✓ → ✓✓ → blue-✓✓ as
  it's delivered/read; open a chat and have the phone type → header subtitle + dots
  bubble + list-row "typing…" appear, then auto-clear; confirm read receipts are
  sent (the phone's outgoing bubbles turn blue) after opening a chat.

## Migration note

Existing DBs auto-add the `status` column (default 0 = "sent"), so historical sent
messages render a single tick until a fresh receipt arrives — acceptable. Typing
state is ephemeral and needs no migration.

## Out of scope (v1)

Group ticks; `events.Presence` online/last-seen header text; sending **our own**
typing indicator as we type (`SendChatPresence`); a user-facing online-visibility
privacy toggle.
