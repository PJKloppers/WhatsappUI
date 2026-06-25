import SwiftUI
import MapKit
import AppKit

/// A MapKit map whose tiles follow the user's `MapProvider` preference. Apple and
/// Google both draw native MapKit tiles (there is no native macOS Google SDK);
/// OpenStreetMap draws real OSM tiles via an `MKTileOverlay`, with the required
/// "© OpenStreetMap contributors" attribution.
///
/// Used two ways:
///  - Static preview (`interactive == false`, `showsPin == true`): a pinned spot,
///    no panning — for the location message bubble.
///  - Interactive (`interactive == true`, `showsPin == false`): pans/zooms and
///    reports the centre back through `centerCoordinate` — for the location
///    picker, which overlays its own fixed centre pin.
struct ProviderMapView: NSViewRepresentable {
    var provider: MapProvider
    var interactive: Bool
    var showsPin: Bool
    /// Centre of the visible region. Two-way: user panning writes back here when
    /// `interactive`; assigning it (search / current location) recentres the map.
    @Binding var centerCoordinate: CLLocationCoordinate2D
    var span: MKCoordinateSpan = MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isZoomEnabled = interactive
        map.isScrollEnabled = interactive
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.setRegion(MKCoordinateRegion(center: centerCoordinate, span: span), animated: false)
        context.coordinator.applyProvider(provider, to: map)
        context.coordinator.applyPin(showsPin ? centerCoordinate : nil, to: map)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        // Keep the coordinator's view reference current so its delegate callbacks
        // write through the live binding and read the current flags.
        context.coordinator.parent = self
        map.isZoomEnabled = interactive
        map.isScrollEnabled = interactive

        context.coordinator.applyProvider(provider, to: map)
        context.coordinator.applyPin(showsPin ? centerCoordinate : nil, to: map)

        // Recentre only when the bound coordinate has moved away from what the map
        // is already showing — otherwise we'd fight the user's own panning.
        let current = map.centerCoordinate
        if abs(current.latitude - centerCoordinate.latitude) > 0.00005 ||
            abs(current.longitude - centerCoordinate.longitude) > 0.00005 {
            context.coordinator.isProgrammaticUpdate = true
            map.setRegion(MKCoordinateRegion(center: centerCoordinate, span: span), animated: true)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: ProviderMapView
        var isProgrammaticUpdate = false

        private var tileOverlay: MKTileOverlay?
        private var pin: MKPointAnnotation?
        private weak var attribution: NSTextField?

        init(_ parent: ProviderMapView) {
            self.parent = parent
        }

        /// Adds/removes the OSM tile overlay and its attribution to match `provider`.
        func applyProvider(_ provider: MapProvider, to map: MKMapView) {
            if provider.usesOSMTiles {
                if tileOverlay == nil {
                    let overlay = MKTileOverlay(urlTemplate: "https://tile.openstreetmap.org/{z}/{x}/{y}.png")
                    overlay.canReplaceMapContent = true
                    map.addOverlay(overlay, level: .aboveLabels)
                    tileOverlay = overlay
                }
                addAttribution(to: map)
            } else if let overlay = tileOverlay {
                map.removeOverlay(overlay)
                tileOverlay = nil
                attribution?.removeFromSuperview()
            }
        }

        /// Drops (or moves/removes) a single pin annotation at `coordinate`.
        func applyPin(_ coordinate: CLLocationCoordinate2D?, to map: MKMapView) {
            guard let coordinate else {
                if let pin { map.removeAnnotation(pin); self.pin = nil }
                return
            }
            if let pin {
                pin.coordinate = coordinate
            } else {
                let annotation = MKPointAnnotation()
                annotation.coordinate = coordinate
                map.addAnnotation(annotation)
                pin = annotation
            }
        }

        private func addAttribution(to map: MKMapView) {
            guard attribution == nil else { return }
            let label = NSTextField(labelWithString: "© OpenStreetMap contributors")
            label.font = .systemFont(ofSize: 9)
            label.textColor = .secondaryLabelColor
            label.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.6)
            label.drawsBackground = true
            label.translatesAutoresizingMaskIntoConstraints = false
            map.addSubview(label)
            NSLayoutConstraint.activate([
                label.trailingAnchor.constraint(equalTo: map.trailingAnchor, constant: -2),
                label.bottomAnchor.constraint(equalTo: map.bottomAnchor, constant: -2),
            ])
            attribution = label
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tile = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tile)
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            if isProgrammaticUpdate {
                isProgrammaticUpdate = false
                return
            }
            guard parent.interactive else { return }
            let center = mapView.centerCoordinate
            // Avoid mutating SwiftUI state during the view-update pass.
            DispatchQueue.main.async { self.parent.centerCoordinate = center }
        }
    }
}
