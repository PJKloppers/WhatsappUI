import SwiftUI
import AVKit
import AVFoundation

/// A tiny shared flag so a playback controller's `deinit` can tell, synchronously,
/// whether its player has been handed to the PiP window — in which case it must
/// not pause the player on the way out. A reference type so both sides see writes.
final class HandoffFlag {
    var handedOff = false
}

/// Owns the app's single system Picture-in-Picture session.
///
/// macOS `AVPictureInPictureController` binds to a live `AVPlayerLayer`, but our
/// inline players live in per-bubble state objects that are torn down the moment
/// a bubble scrolls away or the chat switches. To let a video keep playing in a
/// floating PiP window across those events, this coordinator owns a *persistent*
/// player layer (`hostView`, mounted once behind the main UI) that the PiP
/// controller binds to — decoupling PiP's lifetime from any bubble.
@MainActor
final class PiPCoordinator: NSObject, ObservableObject {
    /// The message id whose video is currently in the PiP window, if any. The
    /// source bubble watches this to swap its inline surface for a placeholder.
    @Published private(set) var activeMessageID: String?

    /// Persistent host whose layer the PiP controller binds to; mounted once,
    /// behind the main UI (see `WhatsAppView`), so it lives for the app's life.
    let hostView = PlayerHostingView()

    /// Called when the user taps the PiP window's return-to-app button, with the
    /// chat the video came from so the app can navigate back to it.
    var onRestore: ((_ chatJID: String) -> Void)?

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?

    /// Inline videos that are currently playing, keyed by message id, so a chat
    /// switch can find the player to pop out before its bubble is destroyed.
    private struct PlayingEntry { let player: AVPlayer; let handoff: HandoffFlag }
    private var playing: [String: PlayingEntry] = [:]

    /// The player handed to PiP and the message it belongs to, retained strongly
    /// so playback survives the source bubble's teardown.
    private var heldPlayer: AVPlayer?
    private var heldMessageID: String?
    private var heldChatJID: String?

    /// Seconds to resume inline playback from after a return-to-app, keyed by
    /// message id. The freshly recreated bubble consumes this to pick up where
    /// the PiP window left off.
    private var pendingResume: [String: Double] = [:]

    /// True between a return-to-app tap and the resulting stop, so the stop
    /// handler knows the user wants to continue inline rather than dismiss.
    private var restoring = false

    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    var isActive: Bool { activeMessageID != nil }

    // MARK: - Registry

    /// Record a now-playing inline video so a chat switch can pop it out.
    func registerPlaying(_ player: AVPlayer, handoff: HandoffFlag, messageID: String) {
        playing[messageID] = PlayingEntry(player: player, handoff: handoff)
    }

    func unregisterPlaying(messageID: String) {
        playing[messageID] = nil
    }

    /// Resume point (seconds) for a returning inline bubble, consumed once.
    func consumeResume(for messageID: String) -> Double? {
        defer { pendingResume[messageID] = nil }
        return pendingResume[messageID]
    }

    // MARK: - Start

    /// Pop a specific player out to the PiP window (the hover/press button path).
    /// `chatJID` is optional — streamed sources (YouTube) have no backing chat to
    /// navigate back to, so return-to-app just reactivates the app.
    func start(player: AVPlayer, handoff: HandoffFlag, messageID: String, chatJID: String?) {
        begin(player: player, handoff: handoff, messageID: messageID, chatJID: chatJID)
    }

    /// Pop out whatever video is currently playing for `messageID`, looked up in
    /// the registry (the chat-switch path, where the bubble is already going away).
    func startPlaying(messageID: String, chatJID: String?) {
        guard let entry = playing[messageID] else { return }
        begin(player: entry.player, handoff: entry.handoff, messageID: messageID, chatJID: chatJID)
    }

    private func begin(player: AVPlayer, handoff: HandoffFlag, messageID: String, chatJID: String?) {
        guard isSupported, activeMessageID != messageID else { return }

        // The bubble owning this player is about to (or already did) tear down;
        // its deinit must not pause the video now bound for PiP.
        handoff.handedOff = true

        hostView.playerLayer.player = player
        if controller == nil {
            controller = AVPictureInPictureController(playerLayer: hostView.playerLayer)
            controller?.delegate = self
        }
        heldPlayer = player
        heldMessageID = messageID
        heldChatJID = chatJID
        activeMessageID = messageID
        if player.timeControlStatus != .playing { player.play() }

        // PiP can only begin once the layer is rendering a ready item. The player
        // has been playing inline, so this is usually immediate; otherwise wait
        // for it to become possible.
        if controller?.isPictureInPicturePossible == true {
            controller?.startPictureInPicture()
        } else {
            possibleObservation = controller?.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] ctrl, _ in
                guard ctrl.isPictureInPicturePossible else { return }
                Task { @MainActor in
                    self?.possibleObservation = nil
                    ctrl.startPictureInPicture()
                }
            }
        }
    }

    func stop() { controller?.stopPictureInPicture() }

    private func clearHeld() {
        possibleObservation = nil
        heldPlayer = nil
        heldMessageID = nil
        heldChatJID = nil
        activeMessageID = nil
        hostView.playerLayer.player = nil
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PiPCoordinator: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in self.clearHeld() }
    }

    /// Return-to-app: remember where playback is, ask the app to navigate back,
    /// and let inline playback resume from there.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            self.restoring = true
            if let id = self.heldMessageID, let p = self.heldPlayer {
                self.pendingResume[id] = p.currentTime().seconds
            }
            if let chat = self.heldChatJID { self.onRestore?(chat) }
            completionHandler(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            // The off-screen held player always stops; on a return-to-app the
            // fresh inline bubble takes over from `pendingResume` instead.
            self.heldPlayer?.pause()
            self.restoring = false
            self.clearHeld()
        }
    }
}

/// Hosts the coordinator's persistent player layer in the SwiftUI tree. Mounted
/// behind the main UI at a tiny size so it stays in a window (a requirement for
/// PiP to be able to start) without ever being visible.
struct PiPHostBridge: NSViewRepresentable {
    let host: PlayerHostingView
    func makeNSView(context: Context) -> PlayerHostingView { host }
    func updateNSView(_ nsView: PlayerHostingView, context: Context) {}
}
