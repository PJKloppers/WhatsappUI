import Foundation

/// Splits a WhatsApp display name into given/family parts to pre-fill the
/// add-to-Contacts form. Pure and `Contacts`-free so it can be unit-tested.
enum PersonName {
    /// Splits `"First Rest…"` on the first space (given = first word, family = the
    /// rest). A value that is really a phone number — i.e. has no letters — yields
    /// two empty strings, so the form isn't pre-filled with digits.
    static func split(_ raw: String) -> (given: String, family: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let hasLetter = trimmed.contains { $0.isLetter }
        guard hasLetter else { return ("", "") }
        let parts = trimmed.split(separator: " ", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let given = parts.first ?? ""
        let family = parts.count > 1 ? parts[1] : ""
        return (given, family)
    }
}

/// The details of a linked macOS contact, shaped for display in the chat info
/// window. Built from a `CNContact` by `SystemContacts`, but defined here as a
/// plain value type with no `Contacts` dependency so its presentation logic can
/// be unit-tested in isolation.
struct ContactCard: Equatable {
    var name: String
    var organization: String
    var jobTitle: String
    var phones: [LabeledValue]
    var emails: [LabeledValue]
    var addresses: [LabeledValue]
    /// The contact's thumbnail photo bytes, or `nil` when none is saved.
    var imageData: Data?

    /// A labelled value — e.g. ("mobile", "+27 82 …") or ("home", "a@b.com").
    struct LabeledValue: Equatable {
        let label: String
        let value: String
    }

    /// Whether there is any text detail worth a "Contact details" card. The photo
    /// is handled separately by the header, so it does NOT count here.
    var hasDetails: Bool {
        !organization.isEmpty || !jobTitle.isEmpty
            || !phones.isEmpty || !emails.isEmpty || !addresses.isEmpty
    }

    /// One line combining job title and organization for display: "CEO, Acme",
    /// or just whichever is present, or "" when neither is.
    var companyLine: String {
        switch (jobTitle.isEmpty, organization.isEmpty) {
        case (false, false): return "\(jobTitle), \(organization)"
        case (false, true):  return jobTitle
        case (true, false):  return organization
        case (true, true):   return ""
        }
    }
}
