import SwiftUI
import AppKit
import MapKit

/// Which map service renders location bubbles/the picker and handles the
/// "Open in Maps" action. Apple and Google use native MapKit tiles inline (there
/// is no native macOS Google SDK); OpenStreetMap renders real OSM tiles. The
/// external "open"/link actions target each provider's own app or website.
enum MapProvider: String, CaseIterable, Identifiable {
    case apple
    case google
    case openStreetMap

    var id: String { rawValue }

    var label: String {
        switch self {
        case .apple: return "Apple Maps"
        case .google: return "Google Maps"
        case .openStreetMap: return "OpenStreetMap"
        }
    }

    /// True when this provider renders its own (non-Apple) tiles inline. Only
    /// OpenStreetMap does; Apple and Google both draw native MapKit tiles.
    var usesOSMTiles: Bool { self == .openStreetMap }

    /// A web/app URL that shows the coordinate in this provider's interface.
    /// Apple is handled via `MKMapItem.openInMaps` in `open(_:name:)` instead.
    func externalURL(_ c: CLLocationCoordinate2D) -> URL? {
        switch self {
        case .apple:
            return URL(string: "https://maps.apple.com/?ll=\(c.latitude),\(c.longitude)&q=Location")
        case .google:
            return URL(string: "https://www.google.com/maps/search/?api=1&query=\(c.latitude),\(c.longitude)")
        case .openStreetMap:
            return URL(string: "https://www.openstreetmap.org/?mlat=\(c.latitude)&mlon=\(c.longitude)#map=16/\(c.latitude)/\(c.longitude)")
        }
    }

    /// Opens the coordinate in this provider's interface — the Apple Maps app for
    /// `.apple`, the provider's website in the default browser otherwise.
    func open(_ c: CLLocationCoordinate2D, name: String) {
        switch self {
        case .apple:
            let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
            item.name = name.isEmpty ? "Shared location" : name
            item.openInMaps()
        case .google, .openStreetMap:
            if let url = externalURL(c) { NSWorkspace.shared.open(url) }
        }
    }
}

/// User-adjustable appearance preferences, persisted to UserDefaults and shared
/// app-wide. Changing any value republishes and the views (including the
/// `NSGlassEffectView` window background) update live.
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()
    private let store = UserDefaults.standard

    /// How diffuse (frosted) the glass is, 0…1. 0 = sharp/clear and most
    /// see-through; 1 = heavily frosted. Drives both the glass style and an
    /// adjustable frost layer.
    @Published var glassDiffusion: Double { didSet { store.set(glassDiffusion, forKey: K.diffusion) } }
    /// Glass tint colour and how strongly it is applied (0 = untinted).
    @Published var tintColor: Color { didSet { persistTint() } }
    @Published var tintOpacity: Double { didSet { store.set(tintOpacity, forKey: K.tintOpacity) } }
    /// Corner radius of the window glass surface.
    @Published var cornerRadius: Double { didSet { store.set(cornerRadius, forKey: K.radius) } }
    /// Opacity of the app panels over the glass (lower = more glass shows).
    @Published var panelOpacity: Double { didSet { store.set(panelOpacity, forKey: K.panel) } }

    /// Which map service renders location messages and the location picker, and
    /// handles "Open in Maps". Defaults to Apple Maps.
    @Published var mapProvider: MapProvider { didSet { store.set(mapProvider.rawValue, forKey: K.mapProvider) } }

    /// The tint actually handed to the glass view, or nil when untinted.
    var glassTint: NSColor? {
        guard tintOpacity > 0.01 else { return nil }
        return NSColor(tintColor).withAlphaComponent(tintOpacity)
    }

    private enum K {
        static let diffusion = "pref.glassDiffusion"
        static let tint = "pref.tintColor"
        static let tintOpacity = "pref.tintOpacity"
        static let radius = "pref.cornerRadius"
        static let panel = "pref.panelOpacity"
        static let mapProvider = "pref.mapProvider"
    }

    static let defaults = (diffusion: 0.0, tintOpacity: 0.0, radius: 0.0, panel: 0.12)

    private init() {
        glassDiffusion = store.object(forKey: K.diffusion) as? Double ?? Self.defaults.diffusion
        tintOpacity  = store.object(forKey: K.tintOpacity) as? Double ?? Self.defaults.tintOpacity
        cornerRadius = store.object(forKey: K.radius) as? Double ?? Self.defaults.radius
        panelOpacity = store.object(forKey: K.panel) as? Double ?? Self.defaults.panel
        mapProvider = (store.string(forKey: K.mapProvider)).flatMap(MapProvider.init(rawValue:)) ?? .apple
        if let data = store.data(forKey: K.tint),
           let ns = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
            tintColor = Color(nsColor: ns)
        } else {
            tintColor = .black
        }
    }

    func reset() {
        glassDiffusion = Self.defaults.diffusion
        tintColor = .black
        tintOpacity = Self.defaults.tintOpacity
        cornerRadius = Self.defaults.radius
        panelOpacity = Self.defaults.panel
        mapProvider = .apple
    }

    private func persistTint() {
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: NSColor(tintColor),
                                                        requiringSecureCoding: false) {
            store.set(data, forKey: K.tint)
        }
    }
}
