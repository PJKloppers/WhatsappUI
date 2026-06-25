import SwiftUI
import AppKit

/// WhatsApp-inspired palette tuned to the reference macOS screenshot.
enum Theme {
    // The window runs in dark appearance (the glass reads dark), so this is a
    // WhatsApp-dark-mode palette: light text on translucent dark surfaces.

    // Brand / accents
    static let brandGreen = Color(hex: 0x25D366)      // WhatsApp green (logo, send)
    static let teal = Color(hex: 0x53D769)            // header title — bright on dark glass
    static let outgoingBubble = Color(hex: 0x005C4B)  // sent bubble (dark green)
    // Received bubble: an appearance-adaptive light gray so it stays clearly
    // visible against the conversation background (the main window follows the
    // system theme). Light mode gets a soft light gray; dark mode a muted dark
    // gray. `Color.primary` keeps the text legible in either.
    static let incomingBubble = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.22, alpha: 1.0)
            : NSColor(white: 0.90, alpha: 1.0)
    })

    /// The accent gradient for outgoing (user-sent) bubbles and the chat-list
    /// selection. Apple's system `.green` sits roughly halfway between light and
    /// dark, so a single hue fading to 0.9 opacity at the far end gives a subtle
    /// gradient that stays readable under white text in both appearances.
    static let outgoingGradient = LinearGradient(
        colors: [Color.green, Color.green.opacity(0.9)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // Surfaces — translucent so the Liquid Glass / desktop shows through.
    static let railBackground = Color.clear
    // The left chat-list pane is opaque (no glass) — solid WhatsApp dark sidebar.
    static let sidebarBackground = Color(hex: 0x111B21)
    static let sidebarField = Color(hex: 0x202C33)
    static let listBackground = Color.white.opacity(0.06)
    static let conversationBackground = Color(hex: 0xDCEAD7, alpha: 0.14)
    static let dividerLine = Color.white.opacity(0.10)
    static let searchField = Color.white.opacity(0.08)
    static let selectedRow = Color.white.opacity(0.12)

    // Text — light, for legibility on the dark glass.
    static let primaryText = Color(hex: 0xE9EDEF)
    static let secondaryText = Color(hex: 0x8696A0)
    static let timestampText = Color(hex: 0x8696A0)
    static let bubbleMeta = Color(hex: 0xC4CED4)

    // Date / system pills inside the conversation
    static let datePill = Color(hex: 0x182229, alpha: 0.92)
    static let unreadBadge = brandGreen
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

/// Deterministic avatar tint derived from a chat JID so mock rows look distinct.
extension String {
    var avatarColor: Color {
        let palette: [UInt32] = [0x6E8AFA, 0xE7716B, 0x4FB477, 0xE0A458,
                                 0x9B7EDE, 0x4BB1C9, 0xD16BA5, 0x7C8B96]
        let hash = self.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return Color(hex: palette[hash % palette.count])
    }

    /// Initials for a name (max two letters), used in the avatar fallback.
    var initials: String {
        let parts = self.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map(String.init)
        let joined = letters.joined().uppercased()
        return joined.isEmpty ? "#" : joined
    }
}
