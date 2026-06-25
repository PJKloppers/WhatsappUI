import Contacts
import Foundation

/// Bridges the app to the macOS Contacts app so a chat whose phone number is
/// saved in the user's address book shows that saved name — mirroring how
/// WhatsApp itself treats your contacts as the source of truth.
///
/// The whole address book is read once into an in-memory index keyed by
/// `PhoneMatch.normalizedKey`, so per-chat lookups are pure dictionary hits with
/// matching semantics we fully control. The index reloads when Contacts changes.
///
/// All mutable state is touched on the main actor; only the (potentially slow)
/// address-book enumeration runs off it.
@MainActor
final class SystemContacts: ObservableObject {
    /// What the lightweight chat-list index holds per phone number: the display
    /// name (used to overlay the list) and the contact's identifier (used to fetch
    /// full details on demand when the info window opens).
    private struct Entry {
        let name: String
        let identifier: String
    }

    private let store = CNContactStore()
    private var index: [String: Entry] = [:]

    /// Invoked after the index (re)loads so the owner can re-apply names to the
    /// chat list (the load is asynchronous and may finish after the first paint).
    var onUpdate: (() -> Void)?

    init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(storeChanged),
            name: .CNContactStoreDidChange, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Whether the user has granted Contacts access. Used to decide whether to
    /// offer "Add to Contacts" — without access we can't know if a chat is already
    /// saved, so we don't claim it isn't.
    var isAuthorized: Bool {
        CNContactStore.authorizationStatus(for: .contacts) == .authorized
    }

    /// The saved contact name for a chat, or `nil` when the chat has no phone
    /// number (groups, `@lid`-only chats) or no matching contact.
    func name(for chat: Chat) -> String? {
        guard let phone = chat.phoneNumber,
              let key = PhoneMatch.normalizedKey(phone) else { return nil }
        return index[key]?.name
    }

    /// The full details of the macOS contact linked to a chat, or `nil` when the
    /// chat has no matching contact / no access. Fetches the single contact's
    /// emails, addresses, company and photo on demand (off the main actor), so the
    /// chat-list index stays lightweight.
    func card(for chat: Chat) async -> ContactCard? {
        guard let phone = chat.phoneNumber,
              let key = PhoneMatch.normalizedKey(phone),
              let identifier = index[key]?.identifier else { return nil }
        let store = self.store
        return await Task.detached(priority: .userInitiated) {
            Self.fetchCard(from: store, identifier: identifier)
        }.value
    }

    /// Requests Contacts permission if it hasn't been decided yet, then loads the
    /// address book. Denied/restricted access is silent — the index stays empty
    /// and existing WhatsApp names are left untouched.
    func requestAccess() {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized:
            reload()
        case .notDetermined:
            store.requestAccess(for: .contacts) { [weak self] granted, _ in
                guard granted else { return }
                Task { @MainActor in self?.reload() }
            }
        default:
            break
        }
    }

    @objc private func storeChanged() {
        if CNContactStore.authorizationStatus(for: .contacts) == .authorized {
            reload()
        }
    }

    /// Creates a new contact in the macOS address book, then refreshes the index
    /// so the chat immediately links to it. Returns `false` when access is denied
    /// or the save fails. Contacts access (`.contacts`) covers both read and write.
    func addContact(givenName: String, familyName: String, phone: String,
                    organization: String, imageData: Data?) async -> Bool {
        let store = self.store
        let saved = await Task.detached(priority: .userInitiated) {
            Self.saveContact(to: store, given: givenName, family: familyName,
                             phone: phone, organization: organization, imageData: imageData)
        }.value
        if saved { await reloadAndWait() }
        return saved
    }

    /// Fire-and-forget index refresh (used on launch and on store changes).
    private func reload() {
        Task { await reloadAndWait() }
    }

    /// Rebuilds the index off the main actor and publishes it, awaiting completion
    /// so callers (e.g. after adding a contact) can rely on the index being fresh.
    private func reloadAndWait() async {
        let store = self.store
        let built = await Task.detached(priority: .utility) {
            Self.buildIndex(from: store)
        }.value
        guard let built else { return }
        index = built
        onUpdate?()
    }

    /// Reads the whole address book into a number→name index. Runs off the main
    /// actor (it can be slow). Returns `nil` if enumeration fails (e.g. access was
    /// revoked mid-flight) so the caller keeps the previous index.
    nonisolated private static func buildIndex(from store: CNContactStore) -> [String: Entry]? {
        let keys = [
            CNContactIdentifierKey, CNContactGivenNameKey, CNContactFamilyNameKey,
            CNContactNicknameKey, CNContactOrganizationNameKey,
            CNContactPhoneNumbersKey,
        ] as [CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var built: [String: Entry] = [:]
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                let name = displayName(for: contact)
                guard !name.isEmpty else { return }
                let entry = Entry(name: name, identifier: contact.identifier)
                for number in contact.phoneNumbers {
                    if let key = PhoneMatch.normalizedKey(number.value.stringValue) {
                        built[key] = entry
                    }
                }
            }
        } catch {
            return nil
        }
        return built
    }

    /// Fetches one contact's full details and maps them to a `ContactCard`. Runs
    /// off the main actor. Returns `nil` if the contact can't be fetched.
    nonisolated private static func fetchCard(from store: CNContactStore, identifier: String) -> ContactCard? {
        let keys = [
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
            CNContactOrganizationNameKey, CNContactJobTitleKey,
            CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
            CNContactPostalAddressesKey, CNContactThumbnailImageDataKey,
        ] as [CNKeyDescriptor]
        guard let c = try? store.unifiedContact(withIdentifier: identifier, keysToFetch: keys) else {
            return nil
        }
        let addressFormatter = CNPostalAddressFormatter()
        addressFormatter.style = .mailingAddress
        return ContactCard(
            name: displayName(for: c),
            organization: c.organizationName.trimmingCharacters(in: .whitespaces),
            jobTitle: c.jobTitle.trimmingCharacters(in: .whitespaces),
            phones: c.phoneNumbers.map {
                ContactCard.LabeledValue(label: labelText($0.label), value: $0.value.stringValue)
            },
            emails: c.emailAddresses.map {
                ContactCard.LabeledValue(label: labelText($0.label), value: $0.value as String)
            },
            addresses: c.postalAddresses.map {
                ContactCard.LabeledValue(label: labelText($0.label),
                                         value: addressFormatter.string(from: $0.value))
            },
            imageData: c.thumbnailImageData
        )
    }

    /// Writes a new contact to the default container. Runs off the main actor.
    /// Returns `false` if the save throws (e.g. write access denied).
    nonisolated private static func saveContact(to store: CNContactStore, given: String,
                                                family: String, phone: String, organization: String,
                                                imageData: Data?) -> Bool {
        let contact = CNMutableContact()
        contact.givenName = given.trimmingCharacters(in: .whitespaces)
        contact.familyName = family.trimmingCharacters(in: .whitespaces)
        contact.organizationName = organization.trimmingCharacters(in: .whitespaces)
        contact.imageData = imageData
        let trimmedPhone = phone.trimmingCharacters(in: .whitespaces)
        if !trimmedPhone.isEmpty {
            contact.phoneNumbers = [
                CNLabeledValue(label: CNLabelPhoneNumberMobile,
                               value: CNPhoneNumber(stringValue: trimmedPhone))
            ]
        }
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        do {
            try store.execute(request)
            return true
        } catch {
            return false
        }
    }

    /// Localizes a `CNLabeledValue` label ("_$!<Mobile>!$_" → "mobile"), or "" when
    /// the value carries no label.
    nonisolated private static func labelText(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        return CNLabeledValue<NSString>.localizedString(forLabel: raw)
    }

    /// The friendliest non-empty name for a contact: full name, then nickname,
    /// then organization.
    nonisolated private static func displayName(for c: CNContact) -> String {
        let full = [c.givenName, c.familyName]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        if !full.isEmpty { return full }
        if !c.nickname.isEmpty { return c.nickname }
        return c.organizationName.trimmingCharacters(in: .whitespaces)
    }
}
