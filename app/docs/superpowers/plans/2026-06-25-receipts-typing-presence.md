# Receipts (ticks) + Typing/Recording indicator — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Spec:** `../../../../docs/superpowers/specs/2026-06-25-receipts-typing-presence-design.md` (repo root `docs/superpowers/specs/`).

**Goal:** (A) Render delivery/read **ticks** on our sent message bubbles by consuming `*events.Receipt`, and make `MarkRead` actually send read receipts so contacts get their blue ticks. (B) Show a **typing…/recording…** indicator (conversation header + three-dot bubble + green chat-list row) by enabling presence on connect, subscribing to the open chat, and consuming `*events.ChatPresence`.

**Architecture:** Both features ride the existing event seam — a new `case` in `engine.go`'s `handleEvent` broadcasts a new JSON event type through the `Hub`; Swift's `EngineEvent.parse` decodes a new case; `AppState` updates `@Published` state; views react. Receipts also add a persisted `status` column + an outbound `client.MarkRead`. Typing adds two outbound calls (`SendPresence`, `SubscribePresence`) and ephemeral (non-persisted) `AppState` typing state.

**Tech stack:** Go (whatsmeow, modernc sqlite) compiled to `libwaengine.a`; Swift/SwiftUI/AppKit; C ABI bridge.

## Global Constraints

- Platform floor: **macOS 26**; app is **not sandboxed** (network needs no entitlement).
- **Repo is not under version control** — every task ends with a green build, **not** a commit.
- **Two build surfaces:**
  - Go engine: from `/Users/paulkloppers/Developer/WhatsappUI/engine` run `go build ./...` and `go test ./...`. After Go edits the static archive must be rebuilt — `./build-archive.sh` (or let the Xcode run-script do it during the app build).
  - Swift app: from `/Users/paulkloppers/Developer/WhatsappUI/app` run
    `xcodebuild -project WhatsAppUI.xcodeproj -scheme WhatsAppUI -configuration Debug build`.
    The run-script phase recompiles the engine archive first, so a successful app build also covers the Go side. If code-signing blocks the CLI build, build once in the Xcode GUI.
- **No Xcode test target** — Swift is verified by a green build + manual run; Go logic is unit-tested with `go test` (the engine already has `events_test.go`, `lidmerge_test.go`).
- **No synchronized file groups** (objectVersion 77): any *new* `.swift` file must be hand-registered in `project.pbxproj`. **This plan adds no new Swift files** — the two small new views are inlined into existing files — so no `project.pbxproj` edits are needed.
- **Scope:** ticks are **1:1 only** (group JID `@g.us` → no glyph). Typing subscription is **open-chat-only**. Sending our *own* typing state, online/last-seen text, and a privacy toggle are out of scope.

---

## Feature A — Delivery / read receipts (ticks)

### Task 1: Persist message `status` + helpers (Go, TDD)

**Files:**
- Modify: `engine/store.go` (migrations ~72, `Message` struct ~92, `app_messages` SELECTs/scan ~244-300)
- Create test: `engine/receipts_test.go`

**Interfaces produced:**
- `Message.Status int` (json `status`).
- `func updateMessageStatus(ctx context.Context, db *sql.DB, chatJID string, ids []string, status int) error` — monotonic.
- `func latestInboundMessage(ctx context.Context, db *sql.DB, chatJID string) (id string, senderJID string, ok bool, err error)`.

- [ ] **Step 1: Add the migration.** In the `migrations` slice (`store.go:72-78`), append:
```go
	`ALTER TABLE app_messages ADD COLUMN status INTEGER NOT NULL DEFAULT 0`,
```
(Applied by the existing `for _, stmt := range migrations` loop at `store.go:149-151`; safe/idempotent on existing DBs.)

- [ ] **Step 2: Add the struct field.** In `type Message struct` (`store.go:92-111`), after `TS`:
```go
	// Delivery state of a sent (from_me) message: 0=sent, 1=delivered, 2=read.
	// Always 0 for inbound messages and (for now) group messages.
	Status int `json:"status"`
```

- [ ] **Step 3: SELECT + scan the column.** In **both** `listMessages` and `listMessagesBefore` (`store.go:244`, `:252`): add `, status` to the end of the `SELECT chat_jid, …, event_json, ts` column list, and add `&m.Status` to the matching `rows.Scan(...)` call (`store.go:275-276`) after `&m.TS`. (The `event_json, ts` ordering must stay; append `status` last in both the SELECT and the Scan.)

- [ ] **Step 4: Write the failing test** (`engine/receipts_test.go`): open an in-memory/temp sqlite via the same path `NewEngine`/`initSchema` uses, insert a from_me message with status 0, then:
  - `updateMessageStatus(…, status=1)` → row is 1.
  - `updateMessageStatus(…, status=2)` → row is 2.
  - `updateMessageStatus(…, status=1)` again → row **stays 2** (monotonic; never downgrades).
  - insert an inbound (from_me=0) message, assert `latestInboundMessage` returns its id + sender.
  Run `go test ./...` in `engine/` → expect FAIL (helpers undefined).

- [ ] **Step 5: Implement the helpers** in `store.go`:
```go
// updateMessageStatus advances the delivery state of the given sent messages,
// never downgrading (a late "delivered" after "read" is ignored).
func updateMessageStatus(ctx context.Context, db *sql.DB, chatJID string, ids []string, status int) error {
	if len(ids) == 0 {
		return nil
	}
	q := `UPDATE app_messages SET status = ? WHERE chat_jid = ? AND status < ? AND id IN (` +
		placeholders(len(ids)) + `)`
	args := []any{status, chatJID, status}
	for _, id := range ids {
		args = append(args, id)
	}
	_, err := db.ExecContext(ctx, q, args...)
	return err
}

// latestInboundMessage returns the most recent not-from-me message in a chat,
// used to send a cumulative read receipt when the chat is opened.
func latestInboundMessage(ctx context.Context, db *sql.DB, chatJID string) (string, string, bool, error) {
	row := db.QueryRowContext(ctx,
		`SELECT id, sender_jid FROM app_messages
		 WHERE chat_jid = ? AND from_me = 0 ORDER BY ts DESC LIMIT 1`, chatJID)
	var id, sender string
	switch err := row.Scan(&id, &sender); err {
	case nil:
		return id, sender, true, nil
	case sql.ErrNoRows:
		return "", "", false, nil
	default:
		return "", "", false, err
	}
}
```
Add a small `placeholders(n int) string` helper returning `?,?,…` if one doesn't already exist (grep first; reuse if present).

- [ ] **Step 6:** `go build ./...` and `go test ./...` in `engine/` → expect PASS.

---

### Task 2: Consume `*events.Receipt` (Go, TDD)

**Files:**
- Modify: `engine/engine.go` (`handleEvent` switch ~554-578)
- Modify test: `engine/receipts_test.go`

**Interfaces produced:** new broadcast event `{"type":"receipt","data":{"chat_jid":string,"ids":[string],"status":int}}`; helper `receiptStatus(t types.ReceiptType) (int, bool)`.

- [ ] **Step 1: Add the mapping helper** (in `engine.go`, near `handleEvent`):
```go
// receiptStatus maps a whatsmeow receipt type to our 0/1/2 status, and whether
// it's a status we track (sender/retry receipts are ignored).
func receiptStatus(t types.ReceiptType) (int, bool) {
	switch t {
	case types.ReceiptTypeDelivered: // ""
		return 1, true
	case types.ReceiptTypeRead, types.ReceiptTypeReadSelf:
		return 2, true
	case types.ReceiptTypePlayed:
		return 2, true
	default: // sender, retry, …
		return 0, false
	}
}
```
(Ensure `"go.mau.fi/whatsmeow/types"` is imported — it already is.)

- [ ] **Step 2: Add the switch case** in `handleEvent` (`engine.go:554-578`), alongside the others:
```go
	case *events.Receipt:
		e.handleReceipt(ctx, evt)
```
and implement:
```go
// handleReceipt advances sent-message delivery state from an incoming receipt
// and notifies the UI. 1:1 only for now — group receipts are per-participant.
func (e *Engine) handleReceipt(ctx context.Context, evt *events.Receipt) {
	if evt.IsGroup {
		return
	}
	status, ok := receiptStatus(evt.Type)
	if !ok || len(evt.MessageIDs) == 0 {
		return
	}
	chatJID := evt.Chat.String()
	ids := make([]string, len(evt.MessageIDs))
	for i, id := range evt.MessageIDs {
		ids[i] = string(id)
	}
	if err := updateMessageStatus(ctx, e.db, chatJID, ids, status); err != nil {
		e.logger.Printf("receipt: %v", err)
		return
	}
	e.hub.Broadcast(Event{Type: "receipt", Data: map[string]any{
		"chat_jid": chatJID, "ids": ids, "status": status,
	}})
}
```

- [ ] **Step 3: Extend the test** (`receipts_test.go`): table-test `receiptStatus` for `""`→(1,true), `"read"`→(2,true), `"read-self"`→(2,true), `"played"`→(2,true), `"sender"`→(_,false), `"retry"`→(_,false). Run `go test ./...` → PASS.

- [ ] **Step 4:** `go build ./...` in `engine/` → PASS.

---

### Task 3: Send read receipts from `MarkRead` (Go)

**Files:**
- Modify: `engine/engine.go` (new `SendReadReceipt` method)
- Modify: `engine/cbridge.go` (`WAEngineMarkRead` ~242-251)

**Interfaces produced:** `func (e *Engine) SendReadReceipt(ctx context.Context, chatJID string) error`.

- [ ] **Step 1: Implement the engine method** (`engine.go`):
```go
// SendReadReceipt marks the chat's latest inbound message read on the network so
// the sender sees blue ticks. Read receipts are cumulative, so the newest inbound
// message stands in for the conversation. No-op when there's nothing inbound.
func (e *Engine) SendReadReceipt(ctx context.Context, chatJID string) error {
	id, senderStr, ok, err := latestInboundMessage(ctx, e.db, chatJID)
	if err != nil || !ok {
		return err
	}
	chat, err := types.ParseJID(chatJID)
	if err != nil {
		return err
	}
	sender := chat // 1:1: the sender is the chat peer
	if senderStr != "" {
		if s, e2 := types.ParseJID(senderStr); e2 == nil {
			sender = s
		}
	}
	return e.client.MarkRead(ctx, []types.MessageID{types.MessageID(id)}, time.Now(), chat, sender)
}
```
(Ensure `time` is imported in `engine.go` — it is.)

- [ ] **Step 2: Wire it into the C export.** In `cbridge.go`'s `WAEngineMarkRead` (~242-251), after the existing `clearUnread(...)` call, before returning 0:
```go
	if err := e.SendReadReceipt(context.Background(), C.GoString(chatJID)); err != nil {
		gLogger.Printf("markread receipt: %v", err)
		// local badge already cleared; receipt failure is non-fatal
	}
```
Keep the function returning 0 on local success even if the network receipt fails (best-effort). The Swift `markRead` wrapper already runs off the main thread; no Swift change needed here.

- [ ] **Step 3:** `go build ./...` in `engine/`, then rebuild the archive: `./build-archive.sh` → expect a fresh `dist/libwaengine.a` + `.h`.

---

### Task 4: Decode `receipt` event + update state (Swift)

**Files:**
- Modify: `app/WhatsAppUI/Models.swift` (`Message` ~59-135; `EngineEvent` ~271-314)
- Modify: `app/WhatsAppUI/AppState.swift` (`handle()` switch ~167-211)

- [ ] **Step 1: Decode `status` on `Message`** (`Models.swift`): add `var status: Int = 0` to the stored properties, a `case status` to `CodingKeys`, and in `init(from:)` `status = try c.decodeIfPresent(Int.self, forKey: .status) ?? 0`. Add `status: Int = 0` to the memberwise initializer signature + assignment (so mock data still compiles).

- [ ] **Step 2: Add the event case** (`Models.swift:271-278`):
```swift
	case receipt(chatJID: String, ids: [String], status: Int)
```
and in `parse(...)` (`:288`), before `default:`:
```swift
		case "receipt":
			if let payload,
			   let chat = payload["chat_jid"] as? String,
			   let ids = payload["ids"] as? [String],
			   let status = (payload["status"] as? NSNumber)?.intValue {
				return .receipt(chatJID: chat, ids: ids, status: status)
			}
			return .unknown(type: type)
```

- [ ] **Step 3: Handle it in `AppState`** (`AppState.swift`, in the `handle()` switch ~184):
```swift
		case .receipt(let chatJID, let ids, let status):
			applyReceipt(chatJID: chatJID, ids: Set(ids), status: status)
```
and add:
```swift
	/// Advance delivery status (monotonic) on sent bubbles in an open conversation.
	private func applyReceipt(chatJID: String, ids: Set<String>, status: Int) {
		guard var loaded = messagesByChat[chatJID] else { return }
		var changed = false
		for i in loaded.indices where ids.contains(loaded[i].id) && loaded[i].status < status {
			loaded[i].status = status
			changed = true
		}
		if changed { messagesByChat[chatJID] = loaded }
	}
```
(`Message.status` must be a `var` for this — confirm Step 1 left it mutable.)

- [ ] **Step 4:** Build the app (`xcodebuild … build` from `app/`) → `BUILD SUCCEEDED`.

---

### Task 5: Render ticks in the bubble (Swift)

**Files:**
- Modify: `app/WhatsAppUI/MessageBubble.swift` (timestamp rows ~140-144 and ~175-177; add an inlined `DeliveryTicks` view)

- [ ] **Step 1: Add the inlined ticks view** at the bottom of `MessageBubble.swift` (no new file → no pbxproj edit):
```swift
/// Sent-message delivery ticks: one check (sent), two gray checks (delivered),
/// two blue checks (read). SF Symbols has no reliable double-check glyph, so two
/// offset checkmarks are composited.
private struct DeliveryTicks: View {
	let status: Int // 0 sent, 1 delivered, 2 read
	private var color: Color { status >= 2 ? Color(red: 0.30, green: 0.65, blue: 0.99) : .secondary }
	var body: some View {
		ZStack(alignment: .leading) {
			Image(systemName: "checkmark")
			if status >= 1 {
				Image(systemName: "checkmark").offset(x: 3.5)
			}
		}
		.font(.system(size: 9, weight: .semibold))
		.foregroundStyle(color)
		.accessibilityHidden(true)
	}
}
```

- [ ] **Step 2: Add a group/eligibility helper** near the top of `MessageBubble` (it already has `message` + `isMe`):
```swift
	/// Ticks show only on our own messages in 1:1 chats (group receipts are
	/// per-participant and out of scope).
	private var showsTicks: Bool { message.fromMe && !message.chatJID.hasSuffix("@g.us") }
```

- [ ] **Step 3: Render beside the timestamp.** At **both** timestamp sites (`MessageBubble.swift:141-143` and `:175-177`), wrap the `Text(Fmt.time(message.date))` in an `HStack(spacing: 3)` and append the ticks:
```swift
				HStack(spacing: 3) {
					Text(Fmt.time(message.date))
						.font(.caption2)
						.foregroundStyle(isMe && !floatsTransparent ? Color.white.opacity(0.8) : Color.secondary)
					if showsTicks { DeliveryTicks(status: message.status) }
				}
```
(Use the same `foregroundStyle` expression that each original site used — the main-bubble site keys off `floatsTransparent`, the caption site does not. Only the `Text` keeps its original style; `DeliveryTicks` supplies its own color.)

- [ ] **Step 4:** Build the app → `BUILD SUCCEEDED`. In a SwiftUI preview or by eye, confirm: a `fromMe` 1:1 message shows one check at status 0, two gray at 1, two blue at 2; inbound and group messages show no ticks.

---

## Feature B — Typing / recording indicator

### Task 6: Enable presence, subscribe, consume `ChatPresence` (Go, TDD)

**Files:**
- Modify: `engine/engine.go` (`Engine` struct ~30; `Connected`/`PushNameSetting` handlers ~557-562; `handleEvent` switch; new `ensureOnline`)
- Modify: `engine/cbridge.go` (new `WAEngineSubscribePresence` export)
- Modify test: `engine/receipts_test.go` (or a new `presence_test.go`)

**Interfaces produced:** `WAEngineSubscribePresence(jid)`; broadcast `{"type":"presence","data":{"chat_jid":string,"state":"composing|paused","media":"text|audio"}}`.

- [ ] **Step 1: Add an online-guard field** to `type Engine struct` (`engine.go:30-48`):
```go
	presenceMu   sync.Mutex
	presenceSent bool
```
(`sync` is already imported by the engine; confirm.)

- [ ] **Step 2: Implement `ensureOnline`** — required before the server sends any presence/typing, and it must tolerate `PushName` not being set yet:
```go
// ensureOnline marks us available exactly once after login. WhatsApp only streams
// presence/typing to online clients. NOTE: this also makes our own online/last-seen
// visible to others — an intentional trade-off for the typing indicator.
func (e *Engine) ensureOnline(ctx context.Context) {
	e.presenceMu.Lock()
	defer e.presenceMu.Unlock()
	if e.presenceSent {
		return
	}
	if err := e.client.SendPresence(ctx, types.PresenceAvailable); err != nil {
		e.logger.Printf("send presence: %v", err) // likely ErrNoPushName; retry on PushNameSetting
		return
	}
	e.presenceSent = true
}
```

- [ ] **Step 2b: Call it from both connect handlers** (`engine.go:557-562`):
```go
	case *events.Connected:
		e.hub.setAuthState("connected")
		go e.refreshContacts(ctx)
		e.startHistoryBackfill()
		go e.ensureOnline(context.Background())
	case *events.PushNameSetting:
		e.hub.setAuthState("connected")
		go e.ensureOnline(context.Background())
```

- [ ] **Step 3: Add the `ChatPresence` case** in `handleEvent`:
```go
	case *events.ChatPresence:
		e.handleChatPresence(evt)
```
and implement (pure mapping → broadcast; ephemeral, nothing persisted):
```go
func (e *Engine) handleChatPresence(evt *events.ChatPresence) {
	media := "text"
	if evt.Media == types.ChatPresenceMediaAudio {
		media = "audio"
	}
	state := "paused"
	if evt.State == types.ChatPresenceComposing {
		state = "composing"
	}
	e.hub.Broadcast(Event{Type: "presence", Data: map[string]any{
		"chat_jid": evt.Chat.String(), "state": state, "media": media,
	}})
}
```

- [ ] **Step 4: Add the subscribe export** in `cbridge.go` (mirror the existing simple exports):
```go
//export WAEngineSubscribePresence
//
// Subscribes to presence (typing/recording) updates for one chat. Call when a
// conversation is opened. Network-backed; call off the main thread.
func WAEngineSubscribePresence(jid *C.char) C.int {
	e := engine()
	if e == nil {
		return 1
	}
	j, err := types.ParseJID(C.GoString(jid))
	if err != nil {
		return 1
	}
	if err := e.client.SubscribePresence(context.Background(), j); err != nil {
		gLogger.Printf("subscribe presence: %v", err)
		return 1
	}
	return 0
}
```
(Add `"go.mau.fi/whatsmeow/types"` to `cbridge.go` imports if not present.)

- [ ] **Step 5: Test** the mapping: a `ChatPresence{State: ChatPresenceComposing, Media: ChatPresenceMediaAudio}` → `state="composing", media="audio"`; `paused`/text → `state="paused", media="text"`. (Factor the mapping into a tiny pure helper if it makes the test cleaner.) `go test ./...` → PASS.

- [ ] **Step 6:** `go build ./...` then `./build-archive.sh` → fresh archive.

---

### Task 7: Subscribe on open + typing state (Swift)

**Files:**
- Modify: `app/WhatsAppUI/EngineBridge.swift` (new `subscribePresence`)
- Modify: `app/WhatsAppUI/Models.swift` (`EngineEvent` + parse)
- Modify: `app/WhatsAppUI/AppState.swift` (`selectedChatID didSet` ~22-30; new typing state + `.presence` handling)

**Interfaces produced:** `EngineBridge.subscribePresence(jid:)`; `AppState.typingByChat: [String: TypingState]`.

- [ ] **Step 1: Bridge wrapper** (`EngineBridge.swift`, mirror `markRead` ~207-209):
```swift
	func subscribePresence(jid: String) {
		_ = withMutableCString(jid) { WAEngineSubscribePresence($0) }
	}
```

- [ ] **Step 2: Event case** (`Models.swift`):
```swift
	case presence(chatJID: String, composing: Bool, recording: Bool)
```
and in `parse(...)`:
```swift
		case "presence":
			if let payload, let chat = payload["chat_jid"] as? String {
				let composing = (payload["state"] as? String) == "composing"
				let recording = (payload["media"] as? String) == "audio"
				return .presence(chatJID: chat, composing: composing, recording: recording)
			}
			return .unknown(type: type)
```

- [ ] **Step 3: Typing state + auto-clear** (`AppState.swift`). Add:
```swift
	struct TypingState: Equatable { var isRecording: Bool }
	@Published var typingByChat: [String: TypingState] = [:]
	private var typingTimers: [String: Task<Void, Never>] = [:]
```
Add the handler and call it from the `handle()` switch:
```swift
		case .presence(let chatJID, let composing, let recording):
			applyPresence(chatJID: chatJID, composing: composing, recording: recording)
```
```swift
	private func applyPresence(chatJID: String, composing: Bool, recording: Bool) {
		typingTimers[chatJID]?.cancel()
		guard composing else { typingByChat[chatJID] = nil; return }
		typingByChat[chatJID] = TypingState(isRecording: recording)
		// WhatsApp doesn't always send "paused"; self-expire after ~10s.
		typingTimers[chatJID] = Task { [weak self] in
			try? await Task.sleep(nanoseconds: 10 * 1_000_000_000)
			guard !Task.isCancelled else { return }
			await MainActor.run { self?.typingByChat[chatJID] = nil }
		}
	}
```

- [ ] **Step 4: Subscribe on chat open.** The `selectedChatID didSet` (`AppState.swift:22-30`) currently only handles the *leaving* chat for PiP. Extend it to subscribe the *entering* chat (live mode only), without disturbing the existing `onChatSwitch` logic:
```swift
	@Published var selectedChatID: String? {
		didSet {
			if let entered = selectedChatID, entered != oldValue, mode == .live {
				let jid = entered
				Task.detached { [engine] in engine?.subscribePresence(jid: jid) }
			}
			guard oldValue != selectedChatID, let left = oldValue else { return }
			onChatSwitch?(left)
		}
	}
```
(Confirm the actual property name for the bridge instance in `AppState` — grep for `EngineBridge`/`engine`; use whatever the live engine handle is. If it's not optional, drop the `?`.)

- [ ] **Step 5:** Build the app → `BUILD SUCCEEDED`.

---

### Task 8: Typing UI — header, bubble, list row (Swift)

**Files:**
- Modify: `app/WhatsAppUI/ConversationView.swift` (header subtitle ~456-462; message list bottom ~141-161; add inlined `TypingIndicatorBubble`)
- Modify: `app/WhatsAppUI/ChatListView.swift` (`lastMessagePreview` ~158-175)

- [ ] **Step 1: Header subtitle.** In `ConversationTitleItem` (`ConversationView.swift:456-462`), show typing in place of / above the number when active. The view needs the chat JID and access to `AppState` (it's an `@EnvironmentObject`/passed-in — match how the surrounding view gets `state`). Replace the number block with:
```swift
			if let t = state.typingByChat[chat.jid] {
				Text(t.isRecording ? "recording…" : "typing…")
					.font(.caption)
					.foregroundStyle(.green)
			} else if let number {
				Text(number)
					.font(.caption)
					.foregroundStyle(.secondary)
			}
```
(Use the chat-id property this view already has; if `ConversationTitleItem` doesn't currently hold `state`, thread it in from the parent the same way other subviews receive it.)

- [ ] **Step 2: Three-dot bubble.** Add an inlined view at the bottom of `ConversationView.swift`:
```swift
/// Incoming "typing" bubble: three dots with a staggered fade, left-aligned like
/// a received message.
private struct TypingIndicatorBubble: View {
	@State private var phase = 0
	private let timer = Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()
	var body: some View {
		HStack(spacing: 4) {
			ForEach(0..<3) { i in
				Circle().frame(width: 7, height: 7)
					.opacity(phase == i ? 1 : 0.3)
			}
		}
		.foregroundStyle(.secondary)
		.padding(.horizontal, 14).padding(.vertical, 10)
		.background(.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.horizontal)
		.onReceive(timer) { _ in phase = (phase + 1) % 3 }
		.transition(.opacity)
	}
}
```
In the message `LazyVStack` (`ConversationView.swift:141-161`), after the `ForEach` of messages, add:
```swift
				if state.typingByChat[chat.jid] != nil {
					TypingIndicatorBubble().id("typing-indicator")
				}
```
Reuse the existing scroll-to-bottom proxy logic (~166-172) so the indicator stays visible when it appears (scroll to `"typing-indicator"` when `typingByChat[chat.jid]` becomes non-nil, falling back to the last message id).

- [ ] **Step 3: Green list row.** In `ChatRow.lastMessagePreview` (`ChatListView.swift:158-175`), short-circuit when typing (the row needs `state`; it already renders `chat` — pass `state.typingByChat[chat.jid]` in, or read the `@EnvironmentObject`):
```swift
	private var lastMessagePreview: some View {
		if let t = state.typingByChat[chat.jid] {
			return AnyView(Text(t.isRecording ? "recording…" : "typing…")
				.font(.callout).foregroundStyle(.green).lineLimit(1))
		}
		// …existing MediaPreview / Text(chat.lastMessageText) branch…
	}
```
(Keep the existing branch intact below the typing check; adjust `@ViewBuilder`/`AnyView` to match the file's style.)

- [ ] **Step 4:** Build the app → `BUILD SUCCEEDED`.

---

### Task 9: Manual verification

**Files:** none (run the real client, paired to a phone).

- [ ] **Step 1: Receipts.** Send a message to a contact. Confirm the bubble shows one check immediately, two gray checks when the phone receives it, two **blue** checks when the contact opens the chat.
- [ ] **Step 2: Outgoing read receipts.** Have the contact send you messages; open the chat in the app. On the contact's phone, their sent bubbles should turn blue (we now call `MarkRead`).
- [ ] **Step 3: Typing.** Open a 1:1 chat and have the contact start typing. Confirm: header shows "typing…", a three-dot bubble appears at the bottom, and the chat-list row shows green "typing…". Have them record a voice note → "recording…". Stop typing → indicator clears within ~10s (or immediately on `paused`).
- [ ] **Step 4: Privacy sanity check.** Confirm the expected trade-off: after connecting, you now appear online to contacts (a consequence of `SendPresence(available)`, required for typing). Note pass/fail per bullet.

---

## Self-Review

- **Spec coverage:** status column + monotonic update + helpers → Task 1; consume `events.Receipt` → Task 2; send read receipts via `MarkRead` → Task 3; Swift decode + state → Task 4; tick glyph (1:1 only) → Task 5; enable online + subscribe + consume `events.ChatPresence` → Task 6; bridge + typing state + subscribe-on-open + auto-clear → Task 7; header/bubble/list-row UI → Task 8; manual verification incl. privacy trade-off → Task 9. No uncovered spec requirement.
- **Placeholder scan:** no TBD/TODO; each step carries concrete code. Two spots flagged for grep-confirm (the `placeholders` helper reuse in Task 1; the `AppState` engine-handle property name + how subviews receive `state` in Tasks 7-8) — these are existing-codebase lookups, not unresolved design.
- **Type consistency:** `Message.status: Int` (Go `Status int` / Swift `var status`), `updateMessageStatus(chatJID, ids, status)`, `latestInboundMessage`, `SendReadReceipt`, broadcast types `"receipt"`/`"presence"`, `EngineEvent.receipt(chatJID:ids:status:)` / `.presence(chatJID:composing:recording:)`, `typingByChat: [String: TypingState]`, and `subscribePresence(jid:)` are used identically across tasks.
- **No new files:** `DeliveryTicks` and `TypingIndicatorBubble` are inlined into existing Swift files, so `project.pbxproj` is untouched. The only new file is the Go test `engine/receipts_test.go`, which Go discovers automatically (no project registration).
- **Build discipline:** Go tasks end with `go build`/`go test` (+ `build-archive.sh` when the C ABI changed in Tasks 3 & 6); Swift tasks end with `xcodebuild … build`, which also recompiles the engine.
