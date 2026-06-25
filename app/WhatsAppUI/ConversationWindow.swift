import SwiftUI

/// A standalone window dedicated to a single conversation — no sidebar, no chat
/// list, just the messages and composer. Opened from the chat list's "Open in
/// New Window" command (see `ChatListView`), mirroring iMessage's behaviour.
///
/// The `chatID` is the window's restoration value, supplied by the
/// value-based `WindowGroup` in `WhatsAppUIApp`. Reusing the same value brings
/// an already-open conversation window to the front instead of duplicating it.
struct ConversationWindow: View {
    @EnvironmentObject var state: AppState
    let chatID: String?

    var body: some View {
        Group {
            if let chatID {
                NavigationStack {
                    ConversationView(chatID: chatID)
                        // Name the window (Window menu / Mission Control) but hide
                        // the visible title-bar text — the `ConversationTitleItem`
                        // toolbar piece already shows the contact, so the plain
                        // title would just repeat the number.
                        .navigationTitle(windowTitle(chatID))
                        .background(WindowAccessor { window in
                            // Hide the title text (the `ConversationTitleItem`
                            // already shows the contact), but keep the titlebar
                            // opaque so the navbar renders as a solid native
                            // Liquid Glass bar rather than letting the messages
                            // scroll through behind it.
                            window.titleVisibility = .hidden
                            window.titlebarAppearsTransparent = false
                        })
                }
                .onAppear { state.openConversation(chatID: chatID) }
            } else {
                ContentUnavailableView("Conversation unavailable",
                                       systemImage: "bubble.left")
            }
        }
        .frame(minWidth: 420, minHeight: 480)
    }

    private func windowTitle(_ chatID: String) -> String {
        state.chats.first { $0.id == chatID }?.displayName ?? "Conversation"
    }
}
