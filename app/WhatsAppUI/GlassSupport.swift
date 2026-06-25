import SwiftUI

// Liquid Glass helpers (macOS 26+) with graceful fallback to materials on older
// systems. Glass belongs on the floating navigation layer — the icon rail,
// search field, filter chips, header controls, the composer — never on the
// content (message bubbles, chat rows) itself.

extension View {
    /// Applies a Liquid Glass effect within `shape`, falling back to an
    /// ultra-thin material on pre-macOS 26 systems.
    @ViewBuilder
    func liquidGlass(in shape: some Shape = Capsule(),
                     tint: Color? = nil,
                     interactive: Bool = false,
                     clear: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = {
                var g: Glass = clear ? .clear : .regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            self.glassEffect(base, in: shape)
        } else {
            self.background(shape.fill(.ultraThinMaterial))
        }
    }
}

extension View {
    /// Applies a translucent Liquid Glass surface to a message bubble, tinted by
    /// the bubble's accent color so it still reads as green (sent) or neutral
    /// (received) while letting the wallpaper / desktop glow through. Falls back
    /// to a tinted material on pre-macOS 26 systems. A `transparent` bubble
    /// (floating media / link-only) gets no surface at all.
    @ViewBuilder
    func glassBubble(in shape: some Shape, tint: Color?, transparent: Bool) -> some View {
        if transparent {
            self
        } else if #available(macOS 26.0, *) {
            let glass: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
            self.glassEffect(glass, in: shape)
        } else {
            self
                .background((tint ?? Color.gray).opacity(0.45), in: shape)
                .background(.ultraThinMaterial, in: shape)
        }
    }
}

extension View {
    /// Frosted-glass panel surface that replaces flat white fills. `tint` adds
    /// an optional white wash (0 = pure glass) controlled by the panel-opacity
    /// preference.
    func panelGlass(tint: Double = 0) -> some View {
        self
            .background(Color.white.opacity(tint))
            .background(.ultraThinMaterial)
    }
}

/// Wraps content in a `GlassEffectContainer` (so adjacent glass elements share a
/// sampling region and can morph together) on macOS 26+, and is a passthrough
/// otherwise.
struct GlassContainer<Content: View>: View {
    var spacing: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A circular glass icon button used in the rail and conversation header.
struct GlassIconButton: View {
    /// An SF Symbol name, or `nil` when rendering a custom asset glyph.
    var systemName: String? = nil
    /// An asset-catalog image name (template-rendered), used instead of an SF Symbol.
    var assetName: String? = nil
    var size: CGFloat = 38
    var selected: Bool = false
    var badge: Int = 0
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            glyph
                .font(.system(size: size * 0.42, weight: .regular))
                .foregroundStyle(selected ? Theme.teal : Theme.primaryText)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: Circle(), tint: selected ? Theme.brandGreen.opacity(0.25) : nil, interactive: true)
        .overlay(badgeOverlay, alignment: .topTrailing)
    }

    /// The button's icon: a template-rendered asset glyph when `assetName` is set,
    /// otherwise the SF Symbol named by `systemName`.
    @ViewBuilder
    private var glyph: some View {
        if let assetName {
            Image(assetName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size * 0.52, height: size * 0.52)
        } else if let systemName {
            Image(systemName: systemName)
        }
    }

    @ViewBuilder
    private var badgeOverlay: some View {
        if badge > 0 {
            Text("\(badge)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(Capsule().fill(Theme.unreadBadge))
                .offset(x: 4, y: -2)
        }
    }
}
