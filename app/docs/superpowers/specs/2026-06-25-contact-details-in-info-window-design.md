# Linked macOS contact details in the chat info window

**Date:** 2026-06-25
**Status:** Approved
**Builds on:** `2026-06-25-system-contacts-name-integration-design.md`

## Goal

When a chat is linked to a macOS contact, the chat info window (`ChatInfoWindow`)
shows that contact's extra fields — all phone numbers, emails, postal addresses,
company & job title — and uses the saved contact photo as the avatar. Chats with
no matching contact look exactly as they do now.

## Decisions

- **Fields shown:** all phone numbers, emails, addresses, company + job title.
- **Photo:** use the macOS contact photo as the window avatar when present;
  otherwise the existing WhatsApp / generated avatar.
- **Fetch strategy:** keep the chat-list index lightweight; fetch full details
  on demand when the window opens (rejected: storing every contact's
  emails/addresses/photos in the in-memory index).

## Architecture

### `ContactCard` (new value type)

Presentation model, `Equatable`:

```
struct ContactCard {
    var name: String
    var organization: String        // "" if none
    var jobTitle: String            // "" if none
    var phones:    [LabeledValue]   // (label, value)
    var emails:    [LabeledValue]
    var addresses: [LabeledValue]   // value = formatted multi-line address
    var imageData: Data?            // contact thumbnail, nil if none

    struct LabeledValue { let label: String; let value: String }

    var hasDetails: Bool   // true if any of org/title/phones/emails/addresses present
}
```

### `SystemContacts` changes

- Index value changes from `String` to `(name: String, identifier: String)`.
  `name(for:)` is unchanged for the chat list.
- New: `func card(for chat: Chat) async -> ContactCard?`
  - Resolves the contact identifier from the index via the chat's phone number.
  - Fetches the unified contact off the main actor with
    `CNContactStore.unifiedContact(withIdentifier:keysToFetch:)`, requesting
    given/family/nickname/organization/jobTitle, all phone numbers, emails,
    postal addresses, and `CNContactThumbnailImageDataKey`.
  - Maps to `ContactCard`: phone/email labels via
    `CNLabeledValue.localizedString(forLabel:)`; addresses via
    `CNPostalAddressFormatter.string(from:style:.mailingAddress)`.
  - Returns `nil` when the chat has no matching contact or access is denied.

### `AppState`

- `func contactCard(for chat: Chat) async -> ContactCard?` delegating to
  `systemContacts`.

### `ChatInfoContent` (window)

- `@State private var card: ContactCard?`, loaded in `.task(id: chat.id)` from
  `state.contactCard(for: chat)`.
- **Header avatar:** when `card?.imageData` decodes to an image, render it inside
  the existing circular glass lens; otherwise the current `Avatar`.
- **New "Contact details" `GlassCard`** placed after the existing facts card and
  before Wallpaper. Rows (reusing `InfoRow`): company (+ title), then one row per
  phone / email / address, each labelled. Rendered only when `card?.hasDetails`.
- Existing Type / Phone / Unread facts and the Wallpaper section are unchanged.

## Data flow

```
window opens → .task → AppState.contactCard(for: chat)
                         → SystemContacts: phone → identifier (index)
                         → CNContactStore.unifiedContact(id, keys+thumbnail)  [off main]
                         → ContactCard
             → header photo + "Contact details" card render
```

## Edge cases

- **No match / group / @lid-only / unauthorized:** `card` is `nil`; window
  renders exactly as today.
- **Contact with no extra fields:** `hasDetails` is false; no details card, but a
  saved photo still applies.
- **Multiple values:** every phone/email/address is listed with its label.
- **Async/permission:** fetch is `async`; a slow or empty result never blocks the
  existing UI.
- **Window reused for another chat:** `.task(id: chat.id)` re-runs on chat change.

## Testing

- **TDD (unit, standalone `swiftc`):** pure `ContactCard` helpers — `hasDetails`
  across empty/populated combinations, and the org+title display string
  (org only, title only, both, neither).
- **Integration:** run the app, open the info window for a chat saved in Contacts,
  confirm photo + fields appear; confirm an unsaved chat is unchanged.

## Out of scope

- Editing contacts or writing back to the address book.
- Birthday, notes, social profiles, URLs (not requested).
