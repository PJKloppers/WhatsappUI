import Foundation

/// Pure phone-number matching logic, deliberately free of any `Contacts`
/// dependency so it can be unit-tested in isolation. It turns the many ways a
/// number can be written — `+27 82 228 1816`, `082 228 1816`, `(082) 228-1816`
/// — into a single comparison key.
enum PhoneMatch {
    /// The number of trailing digits used as the match key. Nine digits is long
    /// enough to be specific to one subscriber while ignoring the country-code /
    /// trunk-prefix differences between an E.164 number and the same number as
    /// saved locally in the address book.
    static let keyLength = 9

    /// Reduces a raw phone string to its comparison key: the last `keyLength`
    /// digits (or all of them, if shorter). Returns `nil` when the input has no
    /// digits, so callers can skip unmatchable values.
    static func normalizedKey(_ raw: String) -> String? {
        let digits = raw.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }
        if digits.isEmpty { return nil }
        let s = String(String.UnicodeScalarView(digits))
        if s.count <= keyLength { return s }
        return String(s.suffix(keyLength))
    }
}
