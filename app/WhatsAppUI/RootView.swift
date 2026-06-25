import SwiftUI
import AppKit

/// Top-level router. Switches between the dedicated `LoginView` (when the live
/// engine needs linking), the initial `SyncingView`, and the main `WhatsAppView`
/// once authenticated. Owns window-level chrome: settings sheet and error alert.
struct RootView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var prefs: Preferences
    @EnvironmentObject var pip: PiPCoordinator

    var body: some View {
        content
            .background(WindowAccessor { window in
                WindowStyle.apply(to: window, login: isLoginPhase)
            })
            .onAppear {
                state.bootstrap()
                // When the user taps the PiP window's return-to-app button, bring
                // the source conversation back into view so playback resumes inline.
                pip.onRestore = { chatJID in
                    state.selectedChatID = chatJID
                    NSApp.activate(ignoringOtherApps: true)
                }
                // Leaving a chat while a video plays pops it out to PiP so
                // playback continues (fires before the old bubbles tear down).
                state.onChatSwitch = { [weak state] leftChat in
                    guard let state,
                          let playingID = state.playingVideoID,
                          !pip.isActive else { return }
                    pip.startPlaying(messageID: playingID, chatJID: leftChat)
                }
            }
            .sheet(isPresented: $state.showSettings) {
                SettingsView().environmentObject(state)
            }
            .alert("Engine error", isPresented: errorBinding) {
                Button("OK", role: .cancel) { state.errorMessage = nil }
            } message: {
                Text(state.errorMessage ?? "")
            }
    }

    /// True while the dedicated login panel is showing (compact About-style window).
    private var isLoginPhase: Bool {
        state.mode == .live && (state.auth == .needsPairing || state.auth == .loggedOut)
    }

    @ViewBuilder
    private var content: some View {
        if state.mode == .live && (state.auth == .needsPairing || state.auth == .loggedOut) {
            LoginView()
        } else if state.showSyncScreen {
            SyncingView()
        } else {
            WhatsAppView()
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { state.errorMessage != nil },
                set: { if !$0 { state.errorMessage = nil } })
    }
}
