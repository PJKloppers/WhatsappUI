import SwiftUI

@main
struct WhatsAppUIApp: App {
    // Mode is chosen at launch. Set the WA_MOCK environment variable (in the
    // scheme) to run the UI on mock fixtures without a WhatsApp session;
    // otherwise the app links and drives the real whatsmeow engine.
    @StateObject private var state = AppState(
        mode: ProcessInfo.processInfo.environment["WA_MOCK"] != nil ? .mock : .live
    )
    @StateObject private var prefs = Preferences.shared
    /// Owns the single system Picture-in-Picture session, shared across windows.
    @StateObject private var pip = PiPCoordinator()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .environmentObject(prefs)
                .environmentObject(pip)
                // Drive native accents (sidebar selection, unread badge,
                // controls) off the WhatsApp brand green, matching the bubbles.
                .tint(Theme.brandGreen)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        // Launch at the compact login-panel size; the window grows once
        // authenticated (see WindowStyle in WindowEffects.swift).
        .defaultSize(width: 460, height: 620)

        // Dedicated, sidebar-less windows for a single conversation, opened via
        // the chat list's "Open in New Window" command. The chat JID is the
        // window's value, so reopening the same chat reuses its window.
        WindowGroup(id: WindowID.conversation, for: String.self) { $chatID in
            ConversationWindow(chatID: chatID)
                .environmentObject(state)
                .environmentObject(prefs)
                .environmentObject(pip)
                .tint(Theme.brandGreen)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 520, height: 660)

        // Standalone info window for a single chat, opened by clicking the
        // conversation's title item. Keyed by chat JID so reopening the same
        // chat's info reuses its window.
        WindowGroup(id: WindowID.chatInfo, for: String.self) { $chatID in
            ChatInfoWindow(chatID: chatID)
                .environmentObject(state)
                .environmentObject(prefs)
                .environmentObject(pip)
                .tint(Theme.brandGreen)
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 340, height: 420)
    }
}

/// Stable identifiers for the app's `WindowGroup` scenes.
enum WindowID {
    static let conversation = "conversation"
    static let chatInfo = "chat-info"
}
