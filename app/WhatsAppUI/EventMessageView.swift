import SwiftUI
import EventKit
import MapKit
import AppKit

// MARK: - Event bubble
//
// Renders a WhatsApp "event" message — a scheduled gathering members RSVP to —
// as a self-contained card. The card shows the date/title/description, optional
// location and video-call join link, a Going/Maybe/Not-going control wired to
// the engine, a live RSVP tally, and an "Add to Calendar" button that drops the
// event into the macOS Calendar via EventKit. Mirrors the engine's EventDetails
// (see Models.swift / store.go).

struct EventMessageView: View {
    let message: Message
    var isMe: Bool = false

    @EnvironmentObject var state: AppState
    @State private var calendarStatus: CalendarStatus = .idle

    private enum CalendarStatus: Equatable { case idle, added, denied, failed }

    /// The event payload. The view is only built for event messages, so this is
    /// expected to be non-nil; a defensive fallback keeps it total.
    private var event: EventDetails { message.event ?? EventDetails(name: message.text) }

    private var title: String {
        let n = event.name.isEmpty ? message.text : event.name
        return n.isEmpty ? "Event" : n
    }

    var body: some View {
        // GlassContainer lets the card surface and the glass buttons inside it
        // share one sampling region so they morph together (macOS 26+); it's a
        // passthrough on older systems.
        GlassContainer(spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                header
                if !event.description.isEmpty {
                    Text(event.description)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if event.hasLocation || !event.locationName.isEmpty {
                    locationRow
                }
                if !event.joinLink.isEmpty {
                    joinRow
                }
                Divider().opacity(0.6)
                if event.isCanceled {
                    Label("Event canceled", systemImage: "xmark.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                } else {
                    rsvpControl
                }
                if !event.responses.isEmpty {
                    tally
                }
                addToCalendarButton
            }
            .padding(14)
            .frame(width: 290, alignment: .leading)
            // Frosted glass surface, tinted slightly dark so the text stays legible
            // over whatever conversation content shows through.
            .liquidGlass(in: cardShape, tint: Color.black.opacity(0.18))
            .overlay(cardShape.strokeBorder(Color.white.opacity(0.12)))
            .foregroundStyle(Color.primary)
        }
    }

    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    // MARK: Header (date chip + title)

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            dateChip
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .strikethrough(event.isCanceled)
                    .fixedSize(horizontal: false, vertical: true)
                if let start = event.startDate {
                    Text(Fmt.eventStamp(start))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if event.isCall {
                    Label("Call event", systemImage: "video.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// A calendar-style date chip (month over day), or a generic glyph when the
    /// event carries no start time.
    @ViewBuilder
    private var dateChip: some View {
        if let start = event.startDate {
            VStack(spacing: 0) {
                Text(Fmt.monthAbbrev(start))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(Theme.brandGreen)
                Text(Fmt.dayNumber(start))
                    .font(.title3.weight(.bold))
                    .padding(.vertical, 2)
            }
            .frame(width: 46)
            .liquidGlass(in: buttonShape)
            .clipShape(buttonShape)
            .overlay(buttonShape.strokeBorder(Color.white.opacity(0.12)))
        } else {
            Image(systemName: "calendar")
                .font(.title2)
                .foregroundStyle(Theme.brandGreen)
                .frame(width: 46, height: 46)
                .liquidGlass(in: buttonShape)
                .clipShape(buttonShape)
                .overlay(buttonShape.strokeBorder(Color.white.opacity(0.12)))
        }
    }

    // MARK: Rows

    private var locationRow: some View {
        Button {
            openLocationInMaps()
        } label: {
            Label(event.locationName.isEmpty ? "View location" : event.locationName,
                  systemImage: "mappin.and.ellipse")
                .font(.callout)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(event.hasLocation ? Theme.brandGreen : Color.secondary)
        .disabled(!event.hasLocation)
    }

    private var joinRow: some View {
        Button {
            if let url = URL(string: event.joinLink) { NSWorkspace.shared.open(url) }
        } label: {
            Label("Join call", systemImage: "video.fill")
                .font(.callout.weight(.medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.brandGreen)
    }

    // MARK: RSVP

    private var rsvpControl: some View {
        HStack(spacing: 6) {
            rsvpButton(title: "Going", value: "going", symbol: "checkmark.circle.fill", tint: .green)
            rsvpButton(title: "Maybe", value: "maybe", symbol: "questionmark.circle.fill", tint: .orange)
            rsvpButton(title: "Can't go", value: "not_going", symbol: "xmark.circle.fill", tint: .red)
        }
    }

    private func rsvpButton(title: String, value: String, symbol: String, tint: Color) -> some View {
        let selected = event.myResponse == value
        return Button {
            // Tapping the active choice clears it; otherwise set the new one.
            state.respondToEvent(value, eventID: message.id, in: message.chatJID)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .liquidGlass(in: buttonShape,
                         tint: selected ? tint.opacity(0.32) : nil,
                         interactive: true)
            .overlay(
                buttonShape.strokeBorder(selected ? tint.opacity(0.6) : Color.white.opacity(0.08))
            )
            .foregroundStyle(selected ? tint : Color.primary)
        }
        .buttonStyle(.plain)
    }

    /// "3 going · 1 maybe · 2 can't go" — omits zero buckets.
    private var tally: some View {
        let parts: [String] = [
            event.count(of: "going").map(suffix: "going"),
            event.count(of: "maybe").map(suffix: "maybe"),
            event.count(of: "not_going").map(suffix: "can't go"),
        ].compactMap { $0 }
        return Text(parts.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: Calendar

    private var addToCalendarButton: some View {
        Button(action: addToCalendar) {
            Label(calendarLabel, systemImage: calendarSymbol)
                .font(.callout.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .liquidGlass(in: buttonShape,
                             tint: Theme.brandGreen.opacity(calendarStatus == .added ? 0.10 : 0.20),
                             interactive: true)
                .overlay(buttonShape.strokeBorder(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary)
        .disabled(calendarStatus == .added)
    }

    private var buttonShape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }

    private var calendarLabel: String {
        switch calendarStatus {
        case .idle:   return "Add to Calendar"
        case .added:  return "Added to Calendar"
        case .denied: return "Calendar access denied"
        case .failed: return "Couldn't add — try again"
        }
    }

    private var calendarSymbol: String {
        switch calendarStatus {
        case .added:  return "checkmark.circle.fill"
        case .denied, .failed: return "exclamationmark.triangle"
        case .idle:   return "calendar.badge.plus"
        }
    }

    private func addToCalendar() {
        let store = EKEventStore()
        let ev = event
        let titleText = title
        let create: (Bool, Error?) -> Void = { granted, _ in
            guard granted else {
                Task { @MainActor in self.calendarStatus = .denied }
                return
            }
            let ekEvent = EKEvent(eventStore: store)
            ekEvent.title = titleText
            let start = ev.startDate ?? Date()
            ekEvent.startDate = start
            ekEvent.endDate = ev.endDate ?? start.addingTimeInterval(3600)
            var notes = ev.description
            if !ev.joinLink.isEmpty {
                notes += (notes.isEmpty ? "" : "\n\n") + ev.joinLink
            }
            ekEvent.notes = notes.isEmpty ? nil : notes
            if !ev.locationName.isEmpty { ekEvent.location = ev.locationName }
            if !ev.joinLink.isEmpty, let url = URL(string: ev.joinLink) { ekEvent.url = url }
            ekEvent.calendar = store.defaultCalendarForNewEvents
            do {
                try store.save(ekEvent, span: .thisEvent)
                Task { @MainActor in self.calendarStatus = .added }
            } catch {
                Task { @MainActor in self.calendarStatus = .failed }
            }
        }
        if #available(macOS 14.0, *) {
            store.requestWriteOnlyAccessToEvents(completion: create)
        } else {
            store.requestAccess(to: .event, completion: create)
        }
    }

    private func openLocationInMaps() {
        guard event.hasLocation else { return }
        let coordinate = CLLocationCoordinate2D(latitude: event.latitude, longitude: event.longitude)
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = event.locationName.isEmpty ? title : event.locationName
        item.openInMaps()
    }
}

private extension Int {
    /// "3 going", or nil when the count is zero (so empty buckets drop out).
    func map(suffix: String) -> String? {
        self > 0 ? "\(self) \(suffix)" : nil
    }
}
