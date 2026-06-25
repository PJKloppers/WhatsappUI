import SwiftUI
import AVFoundation
import AppKit

// MARK: - Video bubble
//
// Shows a download control until the video file is on disk, then plays it inline
// with a custom, lightweight transport layer (centre play button + a slim
// scrubber that reveals on hover). The native `AVPlayerView` chrome is avoided so
// the video renders edge-to-edge with no shaded chat-bubble background — matching
// inline images — and so playback state can drive the grow-on-play animation.

/// A video attachment with download + inline playback.
///
/// - `message`: the video message. `message.mediaURL` resolves once downloaded.
/// - `isMe`: tints the download control for the outgoing (accent) bubble.
struct VideoMessageView: View {
    let message: Message
    var isMe: Bool = false

    @EnvironmentObject var state: AppState
    @EnvironmentObject var pip: PiPCoordinator
    @State private var downloading = false
    @State private var failed = false

    private var tint: Color { isMe ? .white : .accentColor }

    /// The video file, only if it's actually present on disk.
    private var fileURL: URL? {
        guard let url = message.mediaURL,
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    var body: some View {
        if let url = fileURL {
            // While this video plays in the floating PiP window, show a stand-in
            // rather than a second inline player for the same file.
            if pip.activeMessageID == message.id {
                pipPlaceholder
            } else {
                // On-disk videos are draggable out to Finder; streamed sources aren't.
                VideoPlayerSurface(url: url, isMe: isMe, dragURL: url,
                                   messageID: message.id, chatJID: message.chatJID)
            }
        } else {
            downloadView
        }
    }

    /// Shown in the bubble while the video is playing in the system PiP window.
    private var pipPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "pip.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text("Playing in Picture in Picture")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(width: 360, height: 224)
        .background(Color.black.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Compact control shown before the video is downloaded.
    private var downloadView: some View {
        HStack(spacing: 10) {
            Button { Task { await runDownload() } } label: {
                ZStack {
                    Circle()
                        .fill(isMe ? Color.white.opacity(0.18) : Color.accentColor.opacity(0.15))
                        .frame(width: 36, height: 36)
                    if downloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: failed ? "arrow.clockwise" : "arrow.down")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(tint)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(failed ? "Download failed — tap to retry" : "Download video")

            VStack(alignment: .leading, spacing: 4) {
                Label(failed ? "Tap to retry" : "Video", systemImage: "video.fill")
                    .font(.callout)
                MiniProgressBar(active: downloading, tint: tint)
                    .frame(width: 160)
            }
        }
        .frame(minWidth: 220, alignment: .leading)
        .help("File ID: \(message.id)")
    }

    private func runDownload() async {
        guard !downloading else { return }
        downloading = true
        failed = false
        let result = await state.download(message)
        downloading = false
        failed = (result == nil)
    }
}

// MARK: - Player surface + controls

/// The inline video player: the rendered frame plus a custom transport overlay.
/// Owns the playback controller for its lifetime, so the player is torn down when
/// the bubble scrolls away. The surface keeps a fixed size whether paused or
/// playing — no grow-on-play animation.
struct VideoPlayerSurface: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var pip: PiPCoordinator
    @StateObject private var controller: VideoPlaybackController
    private let url: URL
    private let isMe: Bool
    /// When set, the surface can be dragged out as this file. Streamed sources
    /// (e.g. YouTube) leave it nil so there's nothing to drag to Finder.
    private let dragURL: URL?
    /// Identifies this video's message so it can be tracked as the currently-
    /// playing video and so the PiP window knows which message it's showing.
    private let messageID: String?
    /// The chat this video lives in, so PiP's return-to-app can navigate back.
    private let chatJID: String?
    /// Start playing as soon as the surface appears. Used by streamed sources
    /// (YouTube) where the user already tapped a poster's play button, so the
    /// video shouldn't sit paused on a black frame waiting for a second tap.
    private let autoPlay: Bool
    @State private var hovering = false

    private static let baseWidth: CGFloat = 360
    private static let baseHeight: CGFloat = 224

    init(url: URL, isMe: Bool, dragURL: URL? = nil, messageID: String? = nil,
         chatJID: String? = nil, autoPlay: Bool = false) {
        self.url = url
        self.isMe = isMe
        self.dragURL = dragURL
        self.messageID = messageID
        self.chatJID = chatJID
        self.autoPlay = autoPlay
        _controller = StateObject(wrappedValue: VideoPlaybackController(url: url))
    }

    /// Controls stay visible while paused; while playing they reveal on hover.
    private var showControls: Bool { hovering || !controller.isPlaying }

    var body: some View {
        ZStack(alignment: .bottom) {
            PlayerLayerView(player: controller.player)

            // Full-surface tap target toggles play/pause.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { controller.toggle() }

            // Centre play affordance whenever the video is not playing. The
            // enclosing ZStack is bottom-aligned (for the control bar), so the
            // overlay is expanded to fill and centre the button itself.
            if !controller.isPlaying {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }

            if showControls {
                controlBar
                    .transition(.opacity)
            }
        }
        .frame(width: Self.baseWidth, height: Self.baseHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.easeInOut(duration: 0.18), value: controller.isPlaying)
        .animation(.easeInOut(duration: 0.18), value: showControls)
        .onHover { hovering = $0 }
        // Publish this video's playing state so the conversation list can raise
        // its row's zIndex while it's enlarged (zIndex inside this view only
        // orders its own subviews, not sibling message rows), and register it
        // with the PiP coordinator so a chat switch can pop it out.
        .onChange(of: controller.isPlaying) { _, playing in
            guard let messageID else { return }
            if playing {
                state.playingVideoID = messageID
                pip.registerPlaying(controller.player, handoff: controller.handoff, messageID: messageID)
            } else {
                if state.playingVideoID == messageID { state.playingVideoID = nil }
                pip.unregisterPlaying(messageID: messageID)
            }
        }
        // Resume inline from where the PiP window left off (after a return-to-app),
        // or auto-start streamed sources whose poster was already tapped.
        .onAppear {
            if let messageID, let seconds = pip.consumeResume(for: messageID) {
                controller.resume(at: seconds)
            } else if autoPlay {
                controller.play()
            }
        }
        .onDisappear {
            if state.playingVideoID == messageID { state.playingVideoID = nil }
            if let messageID { pip.unregisterPlaying(messageID: messageID) }
        }
        // Drag the video file out to Finder/Desktop (on-disk sources only).
        .modifier(DraggableFile(url: dragURL))
    }

    private var controlBar: some View {
        HStack(spacing: 8) {
            Button { controller.toggle() } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 14)
            }
            .buttonStyle(.plain)

            Scrubber(fraction: controller.fraction) { controller.seek(toFraction: $0) }
                .frame(height: 14)

            Text(controller.remainingLabel)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)

            // Pop the video out to a floating system Picture-in-Picture window,
            // playing immediately if it wasn't already. (chatJID is optional —
            // streamed sources without a backing chat still get the button.)
            if pip.isSupported, let messageID {
                Button {
                    if !controller.isPlaying { controller.play() }
                    pip.start(player: controller.player, handoff: controller.handoff,
                              messageID: messageID, chatJID: chatJID)
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16)
                }
                .buttonStyle(.plain)
                .help("Play in Picture in Picture")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [.black.opacity(0), .black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
        )
    }
}

/// A slim, draggable progress track. White fill over a translucent base with a
/// small knob; tapping or dragging anywhere seeks to that fraction.
private struct Scrubber: View {
    let fraction: Double
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let clamped = min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: 3)
                Capsule().fill(.white).frame(width: w * clamped, height: 3)
                Circle().fill(.white)
                    .frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.3), radius: 1)
                    .offset(x: w * clamped - 5)
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { onSeek(min(1, max(0, $0.location.x / w))) }
            )
        }
    }
}

// MARK: - Playback controller

/// Wraps an `AVPlayer` and publishes the bits SwiftUI needs: whether it's
/// playing (drives the grow animation) and the current/total time (drives the
/// scrubber). Observers are torn down on deinit.
@MainActor
private final class VideoPlaybackController: ObservableObject {
    let player: AVPlayer

    /// Shared with the PiP coordinator: once the player is handed to the floating
    /// window, this view's teardown must not pause it. Read in `deinit`.
    let handoff = HandoffFlag()

    @Published private(set) var isPlaying = false
    @Published private(set) var current: Double = 0
    @Published private(set) var duration: Double = 0

    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    /// Retains a one-shot observation used to seek once an item becomes ready
    /// when resuming from a PiP return-to-app.
    private var resumeObservation: NSKeyValueObservation?

    init(url: URL) {
        player = AVPlayer(url: url)

        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus == .playing
            Task { @MainActor in self?.isPlaying = playing }
        }

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            // The observer fires on the main queue, so main-actor state is safe to touch.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.current = time.seconds
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                await self.player.seek(to: .zero)
                self.player.pause()
            }
        }
    }

    /// Progress as a 0…1 fraction, safe when the duration is still unknown.
    var fraction: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, current / duration))
    }

    /// Time remaining, formatted `m:ss` (counts down like the Photos app).
    var remainingLabel: String {
        Self.format(max(0, duration - current))
    }

    func toggle() {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            play()
        }
    }

    /// Start (or resume) playback, rewinding first if we're parked at the end.
    func play() {
        if duration > 0, current >= duration - 0.1 {
            player.seek(to: .zero)
        }
        player.play()
    }

    func seek(toFraction f: Double) {
        guard duration > 0 else { return }
        let target = CMTime(seconds: min(1, max(0, f)) * duration, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        current = min(1, max(0, f)) * duration
    }

    /// Seek to `seconds` and play, used when inline playback takes back over from
    /// a PiP window. The fresh player's item may not be ready yet, so defer the
    /// seek until it is.
    func resume(at seconds: Double) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        if player.currentItem?.status == .readyToPlay {
            player.seek(to: target)
            player.play()
        } else {
            resumeObservation = player.currentItem?.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .readyToPlay else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.player.seek(to: target)
                    self.player.play()
                    self.resumeObservation = nil
                }
            }
        }
    }

    private static func format(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        statusObservation?.invalidate()
        resumeObservation?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        // Don't pause a player that's been handed to the PiP window — it must
        // keep playing there after this inline view is torn down.
        if !handoff.handedOff { player.pause() }
    }
}

/// Adds drag-out-to-Finder only when a file URL is present; a nil URL leaves the
/// view non-draggable (used for streamed sources with no local file).
private struct DraggableFile: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url {
            content.onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        } else {
            content
        }
    }
}

// MARK: - Layer host

/// Renders the player into an `AVPlayerLayer` with no native controls, filling
/// the bubble's rounded frame. Wrapping AppKit directly avoids SwiftUI's
/// `VideoPlayer`, whose `_AVKit_SwiftUI` metadata instantiation crashes on this
/// macOS build, and keeps the chrome entirely in our hands.
private struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerHostingView {
        let view = PlayerHostingView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ nsView: PlayerHostingView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }

    static func dismantleNSView(_ nsView: PlayerHostingView, coordinator: ()) {
        nsView.playerLayer.player?.pause()
        nsView.playerLayer.player = nil
    }
}

/// A layer-backed `NSView` that keeps its `AVPlayerLayer` sized to its bounds.
final class PlayerHostingView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer = layer ?? CALayer()
        layer?.addSublayer(playerLayer)
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}
