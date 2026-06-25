import SwiftUI
import AppKit

/// Wraps `NSVisualEffectView` so the desktop blurs *through* the window. Using
/// `.behindWindow` blending (rather than `.withinWindow`) is what samples the
/// content behind the window — the Finder-sidebar / desktop look — instead of
/// just blurring the app's own content.
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        view.state = .active
    }
}

/// The strongest window glass available: Apple's real Liquid Glass material
/// (`NSGlassEffectView`, macOS 26) spanning the window, refracting the desktop
/// behind a non-opaque window. `clear` selects the more see-through `.clear`
/// style over the frostier `.regular`. Falls back to `.behindWindow` vibrancy on
/// older systems. (Technique mirrors the TerminalGlass project.)
struct LiquidGlassBackground: NSViewRepresentable {
    /// 0 = clear/sharp (most refractive), 1 = heavily frosted/diffuse.
    var diffusion: Double = 0
    var tint: NSColor? = nil
    var cornerRadius: CGFloat = 0

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            // A `behindWindow` frost layer rides *on* the glass; its opacity is
            // the continuous diffusion control on top of the coarse style step.
            let frost = NSVisualEffectView()
            frost.material = .underWindowBackground
            frost.blendingMode = .behindWindow
            frost.state = .active
            glass.contentView = frost
            apply(to: glass, frost: frost)
            return glass
        } else {
            let view = NSVisualEffectView()
            view.material = .underWindowBackground
            view.blendingMode = .behindWindow
            view.state = .active
            view.alphaValue = 0.6 + 0.4 * diffusion
            return view
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if #available(macOS 26.0, *), let glass = nsView as? NSGlassEffectView {
            apply(to: glass, frost: glass.contentView as? NSVisualEffectView)
        } else if let view = nsView as? NSVisualEffectView {
            view.alphaValue = 0.6 + 0.4 * diffusion
        }
    }

    @available(macOS 26.0, *)
    private func apply(to glass: NSGlassEffectView, frost: NSVisualEffectView?) {
        glass.tintColor = tint
        glass.cornerRadius = cornerRadius
        // Below the midpoint use the see-through Clear style; above it, the
        // frostier Regular style. The frost layer's alpha fills the in-between.
        glass.style = diffusion < 0.5 ? .clear : .regular
        frost?.alphaValue = diffusion
    }
}

/// Runs a configuration closure against the hosting `NSWindow` whenever the view
/// appears or updates. The bridge SwiftUI lacks for window-level chrome
/// (title-bar transparency, traffic-light buttons, fixed sizing).
struct WindowAccessor: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window { configure(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            if let window = nsView?.window { configure(window) }
        }
    }
}

/// Window chrome presets. The login screen mimics the macOS "About This Mac"
/// panel: a compact, non-resizable window with a transparent title bar and
/// floating traffic lights (minimise / zoom disabled). The authenticated app
/// restores a large, resizable window.
enum WindowStyle {
    static let loginSize = NSSize(width: 460, height: 620)
    static let appSize = NSSize(width: 1180, height: 820)

    static func apply(to window: NSWindow, login: Bool) {
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor

        if login {
            // Keep the panel light, like the About window, regardless of system theme.
            window.appearance = NSAppearance(named: .aqua)
            window.styleMask.remove(.resizable)
            window.isMovableByWindowBackground = true
            window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
            window.standardWindowButton(.zoomButton)?.isEnabled = false
            if abs(window.frame.width - loginSize.width) > 1 {
                window.setContentSize(loginSize)
                window.center()
            }
        } else {
            window.appearance = nil
            window.styleMask.insert(.resizable)
            window.isMovableByWindowBackground = false
            window.standardWindowButton(.miniaturizeButton)?.isEnabled = true
            window.standardWindowButton(.zoomButton)?.isEnabled = true
            // Grow back when returning from the compact login panel.
            if window.frame.width < 700 {
                window.setContentSize(appSize)
                window.center()
            }
        }
    }
}

/// Makes the host window non-opaque with a clear background so the glass can
/// show the desktop. Without this the window stays opaque and the material has
/// nothing to reveal.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            // Render the Liquid Glass in its dark variant so the clear material
            // reads as a consistent dark translucent surface (keeping the light
            // text legible) instead of frosting white over bright wallpapers.
            window.appearance = NSAppearance(named: .darkAqua)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = false
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
