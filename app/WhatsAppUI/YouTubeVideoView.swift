import SwiftUI
import AVFoundation
import AVKit
import AppKit

// MARK: - Inline YouTube bubble
//
// Renders a YouTube link like a sent video: a thumbnail poster with a red play
// button. Tapping resolves a direct stream via YouTubeKit and plays it inline in
// the same AVPlayer chrome as native videos (`VideoPlayerSurface`) — the video is
// streamed, never written to disk. A pop-out button opens the same stream in a
// larger floating window.

/// A chat bubble that streams a YouTube video inline.
struct YouTubeVideoView: View {
    let videoID: String
    var isMe: Bool = false
    /// The backing message's id and chat, threaded into the inline player so it
    /// grows above neighbouring bubbles (zIndex) and can pop out to PiP.
    var messageID: String? = nil
    var chatJID: String? = nil

    @EnvironmentObject var pip: PiPCoordinator
    @State private var phase: Phase = .idle
    @State private var hovering = false
    @State private var meta: YouTubeMetadata?

    /// Playback lifecycle for the inline poster → player transition.
    enum Phase: Equatable {
        case idle           // showing the thumbnail
        case resolving      // fetching the stream URL
        case ready(URL)     // streaming in AVPlayer
        case failed         // extraction failed
    }

    private static let width: CGFloat = 360
    private static let height: CGFloat = 224

    var body: some View {
        VStack(spacing: 0) {
            videoArea
            footer
        }
        .frame(width: Self.width)
        .background(Color(white: 0.12))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(.white.opacity(0.1)))
        .onHover { hovering = $0 }
        .task(id: videoID) { await loadMetadata() }
        .contextMenu {
            if let url = watchURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Label("Open in YouTube", systemImage: "arrow.up.forward.app")
                }
                Button { copyLink() } label: { Label("Copy Link", systemImage: "link") }
                ShareLink(item: url) { Label("Share…", systemImage: "square.and.arrow.up") }
            }
        }
    }

    /// The video region at the top of the card: the PiP stand-in, the inline
    /// player once streaming, or the tappable poster. Clipped to its frame so the
    /// parallaxed (over-scaled) thumbnail never bleeds into the footer.
    private var videoArea: some View {
        Group {
            if let messageID, pip.activeMessageID == messageID {
                // Playing in the floating PiP window — show a stand-in instead of
                // a second inline player for the same stream.
                pipPlaceholder
            } else if case .ready(let url) = phase {
                // Auto-play since the user already tapped the poster's play button.
                // The pop-out control rides on top of the player while it's playing.
                VideoPlayerSurface(url: url, isMe: isMe,
                                   messageID: messageID, chatJID: chatJID, autoPlay: true)
                    .overlay(alignment: .topTrailing) { popOutButton }
            } else {
                poster
                    .frame(width: Self.width, height: Self.height)
                    .overlay(alignment: .topTrailing) { popOutButton }
            }
        }
        .frame(width: Self.width, height: Self.height)
        .clipped()
    }

    /// Title + action chips beneath the video, mirroring the Apple Music card's
    /// footer: a copy-link chip and a system-share chip.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meta?.title ?? "YouTube")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Button { copyLink() } label: {
                    chip {
                        Image(systemName: "link").font(.system(size: 11, weight: .medium))
                        Text("Copy").font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(.plain)

                if let url = watchURL {
                    ShareLink(item: url) {
                        chip {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 11, weight: .medium))
                            Text("Share").font(.system(size: 12, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Rigidly hug the title + chips so the footer is always a thin strip and
        // never absorbs extra height from the row.
        .fixedSize(horizontal: false, vertical: true)
        .background { footerBackdrop }
        // `.background` does NOT clip its content to the host, so the backdrop's
        // scaledToFill thumbnail could otherwise overflow upward over the preview.
        // Clip the whole footer to its own bounds so nothing sits over the preview.
        .clipped()
    }

    /// The footer's backdrop: a second copy of the same thumbnail confined to the
    /// footer region (so it sits *below* the preview and never obstructs it),
    /// placed behind a diffused regular Liquid Glass with a slight dark tint for
    /// legibility. `scaledToFill` keeps the thumbnail's aspect ratio; `.clipped()`
    /// confines it to the footer strip.
    private var footerBackdrop: some View {
        AsyncImage(url: YouTubeLink.thumbnailURL(for: videoID)) { image in
            // Parallax drifts the frosted thumbnail behind the glass as the card
            // scrolls. `scaledToFill` already overflows the short footer vertically,
            // so the drift never reveals an edge (and the footer is clipped anyway).
            image.resizable().scaledToFill()
                .parallaxScroll(14)
        } placeholder: {
            Color(white: 0.12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay { Color.clear.liquidGlass(in: Rectangle(), tint: Color.black.opacity(0.2)) }
    }

    /// A Liquid Glass capsule chip with a hairline border, used for footer actions.
    private func chip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 4) { content() }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .liquidGlass(in: Capsule(), interactive: true)
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .contentShape(Capsule())
    }

    /// Shown while the stream is playing in the system PiP window.
    private var pipPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "pip.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
            Text("Playing in Picture in Picture")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(width: Self.width, height: Self.height)
        .background(Color.black.opacity(0.55))
    }

    // MARK: Poster

    private var poster: some View {
        ZStack {
            AsyncImage(url: YouTubeLink.thumbnailURL(for: videoID)) { image in
                // Static main thumbnail — no parallax here (the parallax lives on
                // the footer's frosted thumbnail copy instead).
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(Color.black.opacity(0.85))
            }
            // Slight scrim so the controls read over any thumbnail.
            Rectangle().fill(Color.black.opacity(0.18))

            switch phase {
            case .resolving:
                // Same glass control as the play button, with a red spinner in
                // place of the triangle. Parallaxed identically so it stays put
                // through the tap → resolving transition.
                glassControl {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.red)
                }
                .parallaxScroll(34)
            case .failed:
                failureOverlay
            default:
                // Foreground layer — drifts well beyond the thumbnail for a
                // pronounced sense of depth.
                playButton.parallaxScroll(34)
            }
        }
        .frame(width: Self.width, height: Self.height)
        .contentShape(Rectangle())
        .onTapGesture { if phase == .idle { resolveAndPlay() } }
    }

    private var playButton: some View {
        glassControl {
            Image(systemName: "play.fill")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.red) // red play glyph carries the YouTube identity
                .offset(x: 1) // optically centre the triangle
        }
    }

    /// The shared circular Liquid Glass control. Clear glass (no colour wash) so it
    /// refracts the thumbnail; whatever red content sits inside carries the YouTube
    /// identity. Interactive press response, with a shadow lifting it off the
    /// thumbnail as a floating control.
    private func glassControl<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: 60, height: 60)
            .liquidGlass(in: Circle(), interactive: true)
            .shadow(color: .black.opacity(0.3), radius: 9, y: 3)
    }

    private var failureOverlay: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.white)
            Text("Couldn't load video")
                .font(.callout)
                .foregroundStyle(.white)
            Button("Open in YouTube") {
                if let url = YouTubeLink.watchURL(for: videoID) {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding()
    }

    @ViewBuilder
    private var popOutButton: some View {
        if hovering {
            Button {
                YouTubePopoutController.shared.open(videoID: videoID, title: meta?.title)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Pop out")
            .padding(6)
            .transition(.opacity)
        }
    }

    // MARK: Actions

    private var watchURL: URL? { YouTubeLink.watchURL(for: videoID) }

    /// Copies the canonical watch link to the system pasteboard.
    private func copyLink() {
        guard let url = watchURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func loadMetadata() async {
        guard meta == nil else { return }
        meta = try? await YouTubeStreamResolver.shared.metadata(for: videoID)
    }

    private func resolveAndPlay() {
        phase = .resolving
        Task {
            do {
                let url = try await YouTubeStreamResolver.shared.streamURL(for: videoID)
                await MainActor.run { phase = .ready(url) }
            } catch {
                await MainActor.run { phase = .failed }
            }
        }
    }
}

// MARK: - Parallax

/// Scroll-driven vertical parallax. Derives a small vertical offset from the
/// view's position within the enclosing `ScrollView`, so the content drifts as the
/// message scrolls past — giving the thumbnail depth. Layered elements use
/// different magnitudes (background small, foreground larger) to separate planes.
/// Purely a render-time effect: it never affects layout.
private struct ParallaxScroll: ViewModifier {
    var magnitude: CGFloat

    func body(content: Content) -> some View {
        content.visualEffect { effect, proxy in
            let frame = proxy.frame(in: .scrollView)
            let viewportH = proxy.bounds(of: .scrollView)?.height ?? frame.height
            // ~-0.5 (top of viewport) … ~+0.5 (bottom), 0 at centre.
            let progress = viewportH > 0 ? (frame.midY - viewportH / 2) / viewportH : 0
            let clamped = max(-0.6, min(0.6, progress))
            return effect.offset(y: clamped * magnitude * 2)
        }
    }
}

private extension View {
    /// Applies scroll-driven vertical parallax with the given drift magnitude (pt).
    func parallaxScroll(_ magnitude: CGFloat) -> some View {
        modifier(ParallaxScroll(magnitude: magnitude))
    }
}

// MARK: - Pop-out window

/// Opens and retains floating YouTube player windows. A window is dropped from the
/// retain set when it closes, so closing the window tears the player down.
@MainActor
final class YouTubePopoutController: NSObject, NSWindowDelegate {
    static let shared = YouTubePopoutController()

    private var windows: Set<NSWindow> = []

    func open(videoID: String, title: String? = nil) {
        let content = YouTubePopoutContent(videoID: videoID)
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = (title?.isEmpty == false) ? title! : "YouTube"
        window.setContentSize(NSSize(width: 720, height: 405)) // 16:9
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        windows.insert(window)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.remove(window)
    }
}

/// The contents of a pop-out window: resolves the stream then plays it full-bleed
/// with the native `AVPlayerView` transport (scrubber, volume, fullscreen, PiP).
private struct YouTubePopoutContent: View {
    let videoID: String

    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let player {
                NativePlayerView(player: player)
            } else if failed {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26))
                    Text("Couldn't load video")
                    Button("Open in YouTube") {
                        if let url = YouTubeLink.watchURL(for: videoID) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                .foregroundStyle(.white)
            } else {
                ProgressView().controlSize(.large).tint(.white)
            }
        }
        .frame(minWidth: 480, minHeight: 270)
        .task { await load() }
    }

    private func load() async {
        do {
            let url = try await YouTubeStreamResolver.shared.streamURL(for: videoID)
            let player = AVPlayer(url: url)
            await MainActor.run {
                self.player = player
                player.play()
            }
        } catch {
            await MainActor.run { failed = true }
        }
    }
}

/// AppKit `AVPlayerView` with floating controls. Used only for the resizable
/// pop-out window — the inline bubble keeps the custom `VideoPlayerSurface` chrome.
private struct NativePlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = true
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}
