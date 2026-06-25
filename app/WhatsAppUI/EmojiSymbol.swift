import SwiftUI
import AppKit

/// A single emoji's SF Symbols counterpart, used to render a lone-emoji message
/// as a crisp system glyph instead of the platform emoji font.
struct EmojiGlyph {
    let symbol: String
    /// Tint for the glyph. `nil` falls back to the bubble's foreground color.
    var tint: Color? = nil
    /// Render with the symbol's built-in multicolor palette rather than a flat tint.
    var multicolor: Bool = false
}

/// Maps emoji to practical SF Symbols equivalents. Currently scoped to the heart
/// emoji, each rendered as `heart.fill` in its matching color — every other emoji
/// keeps rendering as its normal jumbo glyph. Lookups normalize away skin-tone
/// modifiers and the emoji variation selector.
enum EmojiSymbol {
    /// Returns the symbol mapping for `emoji`, or `nil` when there's no good
    /// counterpart *or* the resolved symbol isn't available on this OS (so the
    /// caller can safely fall back to the emoji glyph).
    static func match(_ emoji: String) -> EmojiGlyph? {
        guard let glyph = table[normalize(emoji)] else { return nil }
        guard NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil) != nil else { return nil }
        return glyph
    }

    /// Strip skin-tone modifiers (U+1F3FB–U+1F3FF) and the emoji variation
    /// selector (U+FE0F) so styled variants collapse onto their base emoji.
    private static func normalize(_ s: String) -> String {
        let scalars = s.unicodeScalars.filter { scalar in
            !(0x1F3FB...0x1F3FF).contains(scalar.value) && scalar.value != 0xFE0F
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Keys are normalized at build time, so entries may be typed with their
    /// natural variation selectors / skin tones.
    private static let table: [String: EmojiGlyph] = rawTable.reduce(into: [:]) { dict, pair in
        dict[normalize(pair.key)] = pair.value
    }

    private static let green = Theme.brandGreen

    private static let rawTable: [String: EmojiGlyph] = [
        // Hearts — rendered as a filled heart tinted to match the emoji's color.
        "❤️": EmojiGlyph(symbol: "heart.fill", tint: .red),
        "🧡": EmojiGlyph(symbol: "heart.fill", tint: .orange),
        "💛": EmojiGlyph(symbol: "heart.fill", tint: .yellow),
        "💚": EmojiGlyph(symbol: "heart.fill", tint: green),
        "💙": EmojiGlyph(symbol: "heart.fill", tint: .blue),
        "💜": EmojiGlyph(symbol: "heart.fill", tint: .purple),
        "🖤": EmojiGlyph(symbol: "heart.fill", tint: .primary),
        "🤍": EmojiGlyph(symbol: "heart.fill", tint: .white),
        "💕": EmojiGlyph(symbol: "heart.fill", tint: .pink),
    ]
}
