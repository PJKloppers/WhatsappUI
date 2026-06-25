import Foundation
import AVFoundation
import MusicKit
import MediaPlayer
import AppKit

/// Ensures only one Apple Music card is active at a time. Cards observe
/// `nowPlayingID`; when it changes away from a card, that card stops.
@MainActor
final class AppleMusicCoordinator: ObservableObject {
    static let shared = AppleMusicCoordinator()
    @Published var nowPlayingID: String?
}

/// Hybrid playback for one card: full track via `ApplicationMusicPlayer` when
/// the user is authorized + subscribed, otherwise the 30-second preview via
/// `AVPlayer` with native Now Playing integration.
@MainActor
final class AppleMusicPlaybackController: ObservableObject {
    @Published private(set) var isPlaying = false

    private let link: AppleMusicLink
    private let metadata: AppleMusicMetadata
    private var previewPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?

    init(link: AppleMusicLink, metadata: AppleMusicMetadata) {
        self.link = link
        self.metadata = metadata
    }

    func toggle() async { isPlaying ? pause() : await play() }

    func stopIfPlaying() { if isPlaying { stop() } }

    private func play() async {
        // The play button always previews the 30-second clip in-card. Full
        // playback in the Music app is reached via the  Music / open actions.
        if let url = metadata.previewURL {
            playPreview(url)
        }
    }

    private func playPreview(_ url: URL) {
        let player = AVPlayer(url: url)
        previewPlayer = player
        AppleMusicCoordinator.shared.nowPlayingID = link.id
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.stop() } }
        configureNowPlaying()
        configureRemoteCommands()
        player.play()
        isPlaying = true
    }

    private func pause() {
        previewPlayer?.pause()
        isPlaying = false
        MPNowPlayingInfoCenter.default().playbackState = .paused
    }

    private func stop() {
        previewPlayer?.pause()
        previewPlayer = nil
        isPlaying = false
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        // Only tear down shared/global state if we still own the active-card slot.
        // If a newer card already took over, it owns the ApplicationMusicPlayer, the
        // Now Playing entry and the remote-command targets — don't clobber them.
        if AppleMusicCoordinator.shared.nowPlayingID == link.id {
            AppleMusicCoordinator.shared.nowPlayingID = nil
            let center = MPRemoteCommandCenter.shared()
            center.playCommand.removeTarget(nil)
            center.pauseCommand.removeTarget(nil)
            center.togglePlayPauseCommand.removeTarget(nil)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    // MARK: Now Playing (preview path only; full track feeds the system natively)

    private func configureNowPlaying() {
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPMediaItemPropertyArtist: metadata.artist,
            MPMediaItemPropertyAlbumTitle: metadata.albumTitle,
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
        guard let artURL = metadata.artworkURL else { return }
        // This Task inherits the @MainActor context; the blocking image load is
        // hopped off-main via the detached child, then we return to update the
        // main-thread Now Playing info.
        Task { [weak self] in
            let image = await Task.detached { () -> NSImage? in
                guard let data = try? Data(contentsOf: artURL) else { return nil }
                return NSImage(data: data)
            }.value
            guard let self, self.isPlaying, let image else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
            updated[MPMediaItemPropertyArtwork] = art
            MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.playCommand.addTarget { [weak self] _ in
            self?.previewPlayer?.play()
            self?.isPlaying = true
            if let id = self?.link.id { AppleMusicCoordinator.shared.nowPlayingID = id }
            MPNowPlayingInfoCenter.default().playbackState = .playing
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in await self?.toggle() }; return .success }
    }
}
