import SwiftUI

/// The far-left navigation rail. A single floating glass column with the chats
/// button (the WhatsApp glyph) up top and settings/profile pinned to the bottom.
struct IconRailView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 14) {
            GlassContainer(spacing: 14) {
                VStack(spacing: 14) {
                    // Chats — the only wired-up section, badged with the unread total.
                    GlassIconButton(assetName: "WhatsAppLogo",
                                    selected: true,
                                    badge: state.chats.reduce(0) { $0 + $1.unreadCount })
                }
            }

            Spacer()

            GlassContainer(spacing: 14) {
                VStack(spacing: 14) {
                    GlassIconButton(systemName: "gearshape") { state.showSettings = true }
                    Text("BETA")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.secondaryText)
                    Avatar(name: MockData.selfName, seed: "me", size: 34)
                }
            }
        }
        .padding(.vertical, 18)
        .frame(width: 64)
        .frame(maxHeight: .infinity)
        .background(Theme.railBackground)
    }
}
