# macOS System Contacts — name integration

**Date:** 2026-06-25
**Status:** Approved

## Goal

When a WhatsApp chat's phone number matches a contact saved in the macOS
Contacts app, show that saved contact's name in the chat list and conversation
header — the way WhatsApp itself uses your address book as the source of truth.

## Decisions

- **Precedence:** the macOS contact name **wins** over the WhatsApp push-name.
  Fallback order: macOS contact → WhatsApp name → raw phone number.
- **What to source:** **name only.** Contact photos/avatars are out of scope.
- **Matching:** enumerate the address book once into an in-memory index; resolve
  locally. (Rejected: per-number `CNContactStore` predicate queries — more calls
  and opaque matching semantics.)

## Architecture

The Go engine cannot reach macOS Contacts, so this is entirely Swift-side. Names
are overlaid at the single point where `AppState` ingests chats from the engine,
so every consumer (list rows, conversation title, search) sees one effective
name.

### Components

1. **`SystemContacts.swift`** (new) — `ObservableObject` wrapping `CNContactStore`.
   - `requestAccess()` → `CNContactStore.requestAccess(for: .contacts)`.
   - On grant, `reload()` enumerates contacts (name + phone-number keys) and
     builds an index `[normalizedNumber: String]` → display name.
   - `name(for chat: Chat) -> String?` resolves via the existing
     `Chat.phoneNumber` (E.164), normalizes it, and looks it up.
   - Observes `.CNContactStoreDidChange`; on change, reloads and asks `AppState`
     to re-apply names.
   - Denied / restricted / no match → returns `nil`; behavior is unchanged.

2. **`PhoneMatch`** — a **pure** helper (no `Contacts` dependency) holding the
   normalization + matching logic so it is unit-testable:
   - `normalizedKey(_ raw: String) -> String?` — strips to digits, returns the
     **last 9 digits** (so `+27 82 228 1816` and a locally-saved `082 228 1816`
     both key to `822281816`). Numbers shorter than the key length key on all
     their digits. Empty / non-numeric → `nil`.

3. **Info.plist** — add `INFOPLIST_KEY_NSContactsUsageDescription` to both Debug
   and Release configs in `WhatsAppUI.xcodeproj/project.pbxproj`. No sandbox
   entitlement: the app is not sandboxed.

4. **`AppState` integration**
   - Owns a `SystemContacts` instance; calls `requestAccess()` during
     `bootstrap()`.
   - In `refreshChats()`, after `chats = fetched`, overlay:
     `chat.name = systemContacts.name(for: chat) ?? chat.name`.
   - When contacts finish loading asynchronously or change, re-run
     `refreshChats()` so names appear without a restart.

### Name formatting

From a matched `CNContact`, prefer `givenName + familyName` (trimmed); fall back
to `nickname`, then `organizationName`. Skip contacts that yield an empty name.

## Data flow

```
engine.chats()  ──▶ refreshChats(): chats = fetched
                                     │
                 SystemContacts.name(for: chat)  ◀── index built from CNContactStore
                                     │
                 chat.name = contactName ?? chat.name
                                     ▼
            ChatRow / Conversation title / search (Chat.displayName)
```

## Edge cases

- **No Contacts permission** (denied/restricted/not-determined-then-denied):
  empty index, no overrides, existing names stand. No crash, no repeated prompts.
- **Group chats** and **`@lid`-only chats**: `Chat.phoneNumber` is `nil` → never
  overridden.
- **Contact with multiple numbers:** every number is indexed to that contact.
- **Two contacts sharing a number suffix:** last-writer-wins in the index; an
  acceptable rarity for a personal address book.
- **Async authorization:** the `requestAccess` completion runs off the main
  thread → hop to main before touching `@Published` state and refreshing.

## Testing

- **TDD (unit):** `PhoneMatch.normalizedKey` — E.164 vs local format, country-code
  prefix equivalence, short numbers, formatting characters, empty/non-numeric.
- **Integration:** run the app, confirm a chat whose number is saved in Contacts
  shows the saved name; confirm chats with no matching contact are unchanged.

## Out of scope

- Contact photos / avatars.
- Writing back to Contacts.
- Matching by anything other than phone number (e.g. email).
