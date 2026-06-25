import SwiftUI

/// Standard settings panel. Plain native styling — no glass.
struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var prefs = Preferences.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmLogout = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(.title2.bold())
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider()

            Form {
                Section("Account") {
                    if !state.selfJID.isEmpty {
                        LabeledContent("Logged in as", value: accountLabel)
                    }
                    Button("Log Out…", role: .destructive) {
                        confirmLogout = true
                    }
                }

                Section("Maps") {
                    Picker("Map provider", selection: $prefs.mapProvider) {
                        ForEach(MapProvider.allCases) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }
                    Text("Used for location messages, the location picker, and Open in Maps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 420, height: 400)
        .confirmationDialog("Log out of WhatsApp?",
                            isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Log Out", role: .destructive) {
                state.logout()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need to scan the QR code again to reconnect this device.")
        }
    }

    /// The signed-in account, formatted as a phone number when it is one.
    private var accountLabel: String {
        let user = state.selfJID.split(separator: "@").first.map(String.init) ?? ""
        if !user.isEmpty, user.allSatisfy(\.isNumber) { return "+" + user }
        return state.selfJID
    }
}
