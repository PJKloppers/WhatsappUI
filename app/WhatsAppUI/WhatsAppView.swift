import SwiftUI

/// The main WhatsApp UI shown once the engine is authenticated.
///
/// Built on a native `NavigationSplitView` — the same container Finder, Mail and
/// Safari use — so we get the system sidebar (Liquid Glass material on macOS 26),
/// the automatic collapse-sidebar toolbar button, and native column resizing for
/// free. The chat list is the sidebar; the conversation is the detail and keeps
/// its existing style.
struct WhatsAppView: View {
    @EnvironmentObject var pip: PiPCoordinator
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ChatListView()
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 440)
        } detail: {
            ConversationView()
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 980, minHeight: 680)
        // Mount the PiP coordinator's persistent player layer behind the UI.
        // It must stay in a window for PiP to be able to start, but is tiny and
        // hidden under the opaque chrome so it's never visible.
        .background(alignment: .topLeading) {
            PiPHostBridge(host: pip.hostView)
                .frame(width: 16, height: 16)
                .allowsHitTesting(false)
                .opacity(0.01)
        }
    }
}
