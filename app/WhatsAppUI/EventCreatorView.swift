import SwiftUI

// MARK: - Create Event sheet
//
// Composer "+" → Create Event. Collects the fields of a WhatsApp event — name,
// start (and optional end) time, description, an optional location (via the
// shared LocationPickerView), and an optional video-call join link — then hands
// a built EventDetails back to the caller, which sends it through the engine as
// a native EventMessage. Mirrors the field set of EventDetails (see Models.swift)
// so the outgoing bubble renders with the same EventMessageView the recipient
// sees.

struct EventCreatorView: View {
    /// Called with the assembled event when the user taps Create.
    var onCreate: (EventDetails) -> Void
    var onCancel: () -> Void

    @State private var name = ""
    @State private var description = ""
    // Default to the next round hour, an hour out, so the pickers start somewhere
    // sensible rather than "now".
    @State private var startDate = EventCreatorView.defaultStart
    @State private var hasEnd = false
    @State private var endDate = EventCreatorView.defaultStart.addingTimeInterval(3600)
    @State private var joinLink = ""

    // Location, chosen via the shared picker. 0/empty means "no location".
    @State private var latitude: Double = 0
    @State private var longitude: Double = 0
    @State private var locationName = ""
    @State private var showLocationPicker = false

    private static var defaultStart: Date {
        let cal = Calendar.current
        let base = Date().addingTimeInterval(3600)
        let comps = cal.dateComponents([.year, .month, .day, .hour], from: base)
        return cal.date(from: comps) ?? base
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasLocation: Bool { latitude != 0 || longitude != 0 }
    private var canCreate: Bool { !trimmedName.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Event") {
                    TextField("Name", text: $name)
                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section("When") {
                    DatePicker("Starts", selection: $startDate)
                    Toggle("Set end time", isOn: $hasEnd.animation())
                    if hasEnd {
                        DatePicker("Ends", selection: $endDate, in: startDate...)
                    }
                }

                Section("Details") {
                    Button {
                        showLocationPicker = true
                    } label: {
                        HStack {
                            Label(hasLocation ? (locationName.isEmpty ? "Location set" : locationName)
                                              : "Add location",
                                  systemImage: "mappin.and.ellipse")
                            Spacer()
                            if hasLocation {
                                Button("Clear") { clearLocation() }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(hasLocation ? Theme.brandGreen : Color.primary)

                    TextField("Video call link", text: $joinLink)
                        .textContentType(.URL)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate)
            }
            .padding(12)
        }
        .frame(width: 420, height: 480)
        .sheet(isPresented: $showLocationPicker) {
            LocationPickerView { lat, lng, placeName in
                latitude = lat
                longitude = lng
                locationName = placeName
                showLocationPicker = false
            } onCancel: {
                showLocationPicker = false
            }
        }
    }

    private func clearLocation() {
        latitude = 0
        longitude = 0
        locationName = ""
    }

    private func create() {
        guard canCreate else { return }
        let details = EventDetails(
            name: trimmedName,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            startTS: Int64(startDate.timeIntervalSince1970 * 1000),
            endTS: hasEnd ? Int64(endDate.timeIntervalSince1970 * 1000) : Int64(0),
            joinLink: joinLink.trimmingCharacters(in: .whitespacesAndNewlines),
            latitude: latitude,
            longitude: longitude,
            locationName: locationName
        )
        onCreate(details)
    }
}
