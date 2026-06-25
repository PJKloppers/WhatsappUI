# WhatsApp Events support — design

**Date:** 2026-06-25

## Problem

WhatsApp's **Events** feature lets a user create an event in a chat/group (name,
date/time, end time, description, location, video-call join link). Recipients
RSVP **Going / Maybe / Not going**. On the wire these are whatsmeow
`EventMessage` (creation) and `EncEventResponseMessage` (RSVP) payloads.

Our engine drops them. `extractContent` (`engine/engine.go`) has no case for
`GetEventMessage()`, so it returns `("", "")` and the message is discarded by the
`text == "" && mediaType == ""` guard in `storeLiveMessage` / `storeHistorySync`.
RSVPs are ignored entirely. Result: event messages never reach the DB or UI.

## Key finding: RSVPs are end-to-end encrypted

RSVP responses use the same message-secret encryption as poll votes
(`EncSecretEventResponse = "Event Response"`). whatsmeow ships `BuildPollVote` /
`DecryptPollVote` but **no event equivalents** — only the unexported
`encryptMsgSecret` / `decryptMsgSecret` primitives. whatsmeow is vendored as
editable source, so we add two helpers to `whatsmeow/msgsecret.go`:
`BuildEventResponse` and `DecryptEventResponse`, mirroring the poll-vote code.

## Components & data flow

### 1. whatsmeow (`msgsecret.go`)
- `DecryptEventResponse(ctx, *events.Message) (*waE2E.EventResponseMessage, error)`
  — mirrors `DecryptPollVote`; decrypts `EncEventResponseMessage` using its
  `EventCreationMessageKey`.
- `BuildEventResponse(ctx, eventInfo *types.MessageInfo, response EventResponseType) (*waE2E.Message, error)`
  — marshals an `EventResponseMessage{Response, TimestampMS}`, encrypts via
  `encryptMsgSecret` with `EncSecretEventResponse`, wraps in
  `EncEventResponseMessage{EventCreationMessageKey, EncPayload, EncIV}`.

### 2. Engine — parse & store (`engine.go`, `store.go`)
- `extractContent`: add `case msg.GetEventMessage() != nil: return name, "event"`.
- `eventDetails(msg)` → `EventDetails{Name, Description, StartTS, EndTS, JoinLink,
  Lat, Lng, LocationName, IsCanceled, IsCall}`.
- `Message` gains `Event *EventDetails json:"event,omitempty"`, persisted to a new
  `event_json TEXT` column (migration). Nil for non-events.
- New table `app_event_responses(chat_jid, event_id, responder_jid,
  responder_name, response, ts, PRIMARY KEY(chat_jid,event_id,responder_jid))`.
- Incoming `EncEventResponseMessage`: decrypt, resolve the referenced event id
  from `EventCreationMessageKey.ID`, upsert the response, rebroadcast the event
  message with refreshed `Responses` + `MyResponse`.
- Loading an event message aggregates its responses (counts + own response).

### 3. Engine — send RSVP (`engine.go`, `cbridge.go`)
- `SendEventResponse(ctx, chatJID, eventID, response string) (Message, error)`:
  loads the stored event message proto (from `media_meta`, which we now also keep
  for events so we can reconstruct `MessageInfo`), builds the encrypted response,
  `SendMessage`s it, records our own response locally, returns the refreshed
  event message.
- C export `WAEngineSendEventResponse(chatJID, eventID, response)`. Rebuild
  `libwaengine.a`.

### 4. Swift (`Models.swift`, `EngineBridge.swift`, `EventMessageView.swift`, `MessageBubble.swift`)
- `Message` gains decoded optional `EventDetails` (+ `Responses`, `myResponse`).
- `EngineBridge.sendEventResponse(chat:eventID:response:)`.
- New `EventMessageView`: calendar date block, title, description, location row,
  "Join call" link (if `joinLink`), Going/Maybe/Not-going control (calls engine),
  response summary, **"Add to Calendar"** via EventKit (`EKEventStore` → `EKEvent`).
  Canceled events render disabled/struck-through.
- `MessageBubble` dispatches `mediaType == "event"` to the card (floats
  transparent like `location`).
- Add `NSCalendarsUsageDescription` to the app's Info.plist.

## Testing

- Go: table tests for `extractContent` / `eventDetails`; round-trip
  encrypt→decrypt of an event response; `go build -buildmode=c-archive`.
- Swift: compile the Xcode target; an event from history sync renders as a card;
  "Add to Calendar" creates an `EKEvent`.
- Riskiest path: the encrypted outgoing RSVP — verified against a live event's
  stored message secret.

## Migration note

Existing DBs auto-add the new column/table. Events received before this change
were never stored, so they only appear after a fresh history sync — same
limitation as the original location rollout.
