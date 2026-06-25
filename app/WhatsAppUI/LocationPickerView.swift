import SwiftUI
import MapKit
import CoreLocation

/// Composer "+" → Location sheet. Lets the user pick a point to share three
/// ways — type-ahead place search, panning the map under a fixed centre pin, or
/// "Use Current Location" — then sends it as a `location` message. The selected
/// coordinate is whatever sits under the centre pin; its place name/address is
/// resolved by reverse geocoding (or taken from the chosen search result).
struct LocationPickerView: View {
    /// Called with the chosen coordinate and a human-readable place name.
    var onSend: (_ latitude: Double, _ longitude: Double, _ name: String) -> Void
    var onCancel: () -> Void

    // A neutral default centre used until the user searches, pans, or grants
    // location access (roughly central — replaced the moment anything is picked).
    private static let defaultCenter = CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.0090)

    @State private var selectedCoordinate = LocationPickerView.defaultCenter
    @State private var locationName = ""
    @State private var locationAddress = ""
    /// True once the user has explicitly chosen a spot (search/pin), so a late
    /// "current location" fix doesn't yank their selection away.
    @State private var userPicked = false

    @StateObject private var search = PlaceSearchModel()
    @StateObject private var current = CurrentLocationProvider()
    @ObservedObject private var prefs = Preferences.shared
    @FocusState private var searchFocused: Bool

    private let geocoder = CLGeocoder()

    var body: some View {
        VStack(spacing: 12) {
            header
            searchField
            mapArea
            selectionSummary
            footer
        }
        .padding(16)
        .frame(width: 420, height: 540)
        .onAppear {
            current.onFix = { coord in
                // Ignore a late fix if the user already picked somewhere.
                guard !userPicked else { return }
                recenter(on: coord, markPicked: false)
            }
            // Default to the user's real location the moment the picker opens.
            current.request()
        }
        // Reverse-geocode whenever the centred coordinate changes (user panning or
        // a programmatic recentre), to keep the place name/address current.
        .onChange(of: coordinateKey) { _, _ in reverseGeocode(selectedCoordinate) }
    }

    /// A stable, Equatable key for the selected coordinate so `onChange` fires
    /// when it moves (CLLocationCoordinate2D is not Equatable).
    private var coordinateKey: String {
        "\(selectedCoordinate.latitude),\(selectedCoordinate.longitude)"
    }

    // MARK: - Sections

    private var header: some View {
        HStack {
            Text("Send Location")
                .font(.headline)
            Spacer()
        }
    }

    private var searchField: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search a place or address", text: $search.query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onChange(of: search.query) { _, text in search.update(text) }
                if !search.query.isEmpty {
                    Button {
                        search.update("")
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

            if !search.results.isEmpty {
                searchResults
                    .offset(y: 44)
                    .zIndex(1)
            }
        }
    }

    private var searchResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(search.results.enumerated()), id: \.offset) { index, result in
                    SearchResultRow(result: result) { choose(result) }
                    if index < search.results.count - 1 {
                        Divider().padding(.leading, 38)
                    }
                }
            }
        }
        .frame(maxHeight: 240)
        // Opaque background + shadow so the map below never bleeds through the
        // dropdown and the rows stay legible.
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }

    private var mapArea: some View {
        ProviderMapView(provider: prefs.mapProvider,
                        interactive: true,
                        showsPin: false,
                        centerCoordinate: $selectedCoordinate,
                        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))
            .frame(maxWidth: .infinity, minHeight: 280)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            // The fixed centre marker: a plain circle outline whose geometric
            // centre coincides with the map centre — i.e. the exact coordinate
            // that gets sent.
            .overlay(alignment: .center) {
                Circle()
                    .strokeBorder(Color.red, lineWidth: 2)
                    .frame(width: 24, height: 24)
                    .shadow(radius: 1)
                    .allowsHitTesting(false)
            }
    }

    private var selectionSummary: some View {
        HStack(spacing: 10) {
            Image(systemName: "mappin.and.ellipse").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text(locationName.isEmpty ? "Dropped pin" : locationName)
                    .font(.subheadline).fontWeight(.medium)
                    .lineLimit(1)
                Text(locationAddress.isEmpty ? coordinateLabel : locationAddress)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            Button {
                // An explicit press always wins over any earlier selection.
                userPicked = false
                current.request()
            } label: {
                Label("Use Current Location", systemImage: "location.fill")
            }
            .disabled(current.authorization == .denied || current.authorization == .restricted)
            .help(current.authorization == .denied
                  ? "Location access is denied — enable it in System Settings › Privacy."
                  : "Center on your current location")

            Spacer()

            Button("Cancel", role: .cancel) { onCancel() }
                .keyboardShortcut(.cancelAction)
            Button("Send") {
                onSend(selectedCoordinate.latitude, selectedCoordinate.longitude, sendName)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Helpers

    private var coordinateLabel: String {
        String(format: "%.5f, %.5f", selectedCoordinate.latitude, selectedCoordinate.longitude)
    }

    /// The name shipped on the message — the resolved place name, or the address,
    /// or empty (the renderer falls back to "Shared location").
    private var sendName: String {
        locationName.isEmpty ? locationAddress : locationName
    }

    /// Resolves a tapped search completion to a coordinate and recenters on it.
    private func choose(_ completion: MKLocalSearchCompletion) {
        searchFocused = false
        search.resolve(completion) { coordinate, name in
            locationName = name
            recenter(on: coordinate, markPicked: true)
        }
        search.update("")
    }

    /// Moves the map (and selection) to `coordinate`. `ProviderMapView` animates
    /// to the new centre; `onChange(coordinateKey)` refreshes the address. Set
    /// `markPicked` when the move is an explicit user choice (search), so a late
    /// auto current-location fix won't override it.
    private func recenter(on coordinate: CLLocationCoordinate2D, markPicked: Bool) {
        if markPicked { userPicked = true }
        selectedCoordinate = coordinate
    }

    private func reverseGeocode(_ coordinate: CLLocationCoordinate2D) {
        geocoder.cancelGeocode()
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        geocoder.reverseGeocodeLocation(location) { placemarks, _ in
            guard let place = placemarks?.first else { return }
            if let name = place.name { locationName = name }
            locationAddress = [place.subThoroughfare, place.thoroughfare, place.locality]
                .compactMap { $0 }
                .joined(separator: " ")
        }
    }
}

/// Wraps `MKLocalSearchCompleter` for type-ahead place search, and resolves a
/// chosen completion to a concrete coordinate via `MKLocalSearch`.
final class PlaceSearchModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = ""
    @Published var results: [MKLocalSearchCompletion] = []

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    /// Updates both the bound text and the underlying completer query.
    func update(_ text: String) {
        query = text
        guard !text.isEmpty else {
            results = []
            return
        }
        completer.queryFragment = text
    }

    func resolve(_ completion: MKLocalSearchCompletion,
                 _ handler: @escaping (CLLocationCoordinate2D, String) -> Void) {
        let request = MKLocalSearch.Request(completion: completion)
        MKLocalSearch(request: request).start { response, _ in
            guard let item = response?.mapItems.first else { return }
            handler(item.placemark.coordinate, item.name ?? completion.title)
        }
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = completer.results
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        results = []
    }
}

/// A single place row in the search dropdown — a location glyph, the place name,
/// and its address — with a hover highlight so the hovered result reads clearly.
private struct SearchResultRow: View {
    let result: MKLocalSearchCompletion
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text(result.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    if !result.subtitle.isEmpty {
                        Text(result.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(hovering ? Color.accentColor.opacity(0.15) : Color.clear)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// One-shot current-location provider. Requests When-In-Use authorization and
/// delivers the next fix via `onFix`. Publishes `authorization` so the picker can
/// disable the button when access is denied.
final class CurrentLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var authorization: CLAuthorizationStatus
    var onFix: ((CLLocationCoordinate2D) -> Void)?

    private let manager = CLLocationManager()

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    /// Asks for a single location fix, prompting for permission if needed.
    func request() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            authorization = manager.authorizationStatus
        default:
            manager.requestLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        // macOS reports granted When-In-Use access as `.authorizedAlways`;
        // `.authorizedWhenInUse` is an iOS-only case.
        if authorization == .authorizedAlways {
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        onFix?(coordinate)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { }
}
