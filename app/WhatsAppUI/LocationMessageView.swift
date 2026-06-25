import SwiftUI
import MapKit
import AppKit

// MARK: - Location bubble
//
// Renders a "location" message as a MapKit preview with a pin, and opens the
// spot in Apple Maps when tapped. Coordinates come from the engine's lat/long
// columns. Messages received before location support was added carry no
// coordinates and show an "unavailable" note (they need a history re-sync).

/// A shared-location message shown as a small interactive-looking map preview.
struct LocationMessageView: View {
    let message: Message
    var isMe: Bool = false
    @ObservedObject private var prefs = Preferences.shared

    /// The pin coordinate, or nil when the message has no stored location.
    private var coordinate: CLLocationCoordinate2D? {
        guard message.latitude != 0 || message.longitude != 0 else { return nil }
        return CLLocationCoordinate2D(latitude: message.latitude, longitude: message.longitude)
    }

    private var title: String { message.text.isEmpty ? "Shared location" : message.text }

    var body: some View {
        if let coordinate {
            map(coordinate)
        } else {
            unavailable
        }
    }

    private func map(_ coordinate: CLLocationCoordinate2D) -> some View {
        ProviderMapView(provider: prefs.mapProvider,
                        interactive: false,
                        showsPin: true,
                        centerCoordinate: .constant(coordinate),
                        span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008))
        .frame(width: 260, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        // Static preview — double-click opens the chosen maps provider.
        .allowsHitTesting(false)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(count: 2) { openInMaps(coordinate) }
        .help("Double-click to open in \(prefs.mapProvider.label)")
        .contextMenu {
            Button("Open in \(prefs.mapProvider.label)") { openInMaps(coordinate) }
            Button("Copy Google Maps Link") { copyToPasteboard(googleMapsLink(coordinate)) }
            Button("Copy Coordinates") { copyToPasteboard("\(coordinate.latitude), \(coordinate.longitude)") }
        }
    }

    private var unavailable: some View {
        HStack(spacing: 6) {
            Image(systemName: "mappin.slash")
            Text("Location unavailable")
                .font(.callout)
        }
        .foregroundStyle(.secondary)
        .frame(minWidth: 180, minHeight: 60)
    }

    private func openInMaps(_ coordinate: CLLocationCoordinate2D) {
        prefs.mapProvider.open(coordinate, name: title)
    }

    /// A shareable Google Maps URL pointing at the coordinate.
    private func googleMapsLink(_ coordinate: CLLocationCoordinate2D) -> String {
        "https://www.google.com/maps/search/?api=1&query=\(coordinate.latitude),\(coordinate.longitude)"
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
