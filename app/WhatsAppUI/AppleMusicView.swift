import SwiftUI
import AppKit
import CoreImage
import AVFoundation

/// Owns metadata loading and the playback controller for one card.
@MainActor
final class AppleMusicLoader: ObservableObject {
    enum Phase { case loading, ready(AppleMusicMetadata), failed }
    @Published var phase: Phase = .loading
    @Published var controller: AppleMusicPlaybackController?

    func load(_ link: AppleMusicLink) async {
        if case .ready = phase { return }
        do {
            let meta = try await AppleMusicResolver.shared.metadata(for: link)
            controller = AppleMusicPlaybackController(link: link, metadata: meta)
            phase = .ready(meta)
        } catch {
            phase = .failed
        }
    }
}

/// An Apple Music link rendered as Apple's default Music card: full-bleed
/// artwork with a bottom bar tinted by the artwork's dominant color, white
/// title/artist, the  Music lockup, and a circular red play button. The whole
/// card is the play/pause hit target; "Open in Apple Music" uses the App Intents
/// `OpenURLIntent`.
struct AppleMusicView: View {
    let link: AppleMusicLink
    var isMe: Bool = false
    var messageID: String?
    var chatJID: String?

    @StateObject private var loader = AppleMusicLoader()
    @ObservedObject private var coordinator = AppleMusicCoordinator.shared
    @Environment(\.openURL) private var openURL
    @State private var artwork: NSImage?
    @State private var barColor: Color = Color(white: 0.16)
    /// Animated cover (HLS loop), when Apple publishes one and MusicKit can fetch it.
    @State private var motionURL: URL?

    private let cardWidth: CGFloat = 280
    private let cardHeight: CGFloat = 340
    private let applePink = Color(red: 0.98, green: 0.14, blue: 0.24)
    /// Max vertical drift of the artwork relative to the card as it scrolls.
    private let parallax: CGFloat = 26

    var body: some View {
        content
            .frame(width: cardWidth)
            .task(id: link.id) {
                await loader.load(link)
                guard case .ready(let meta) = loader.phase else { return }
                if let url = meta.artworkURL, let result = await loadArtwork(url) {
                    artwork = result.image
                    barColor = result.barColor
                }
                // Animated cover, if available (MusicKit-gated; nil otherwise).
                motionURL = await AppleMusicResolver.shared.motionArtworkURL(for: link)
            }
            .onChange(of: coordinator.nowPlayingID) { _, id in
                if id != link.id { loader.controller?.stopIfPlaying() }
            }
            // When a playing card scrolls off-screen its @StateObject is torn
            // down; stop here (on-main, before dealloc) so the AVPlayer, Now
            // Playing entry and remote-command targets don't leak.
            .onDisappear { loader.controller?.stopIfPlaying() }
    }

    @ViewBuilder
    private var content: some View {
        switch loader.phase {
        case .loading: skeleton
        case .failed: failedCard
        case .ready(let meta): card(meta)
        }
    }

    private func card(_ meta: AppleMusicMetadata) -> some View {
        ZStack(alignment: .bottom) {
            Group {
                if artwork != nil || motionURL != nil {
                    // Oversized vertically so the parallax offset never reveals an
                    // edge; `.scrollTransition` drifts it against the card frame as
                    // the bubble scrolls through the viewport (phase: -1 → 0 → +1).
                    // The animated cover loops over the static image once it buffers.
                    ZStack {
                        if let artwork {
                            Image(nsImage: artwork).resizable().scaledToFill()
                        }
                        if let motionURL {
                            LoopingVideoView(url: motionURL)
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight + parallax * 2)
                    .scrollTransition(.interactive, axis: .vertical) { view, phase in
                        view.offset(y: phase.value * parallax)
                    }
                } else {
                    Rectangle().fill(.gray.opacity(0.2))
                        .frame(width: cardWidth, height: cardHeight)
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipped()

            // Scrim that melts the artwork into the tinted bar, like Apple's card.
            LinearGradient(colors: [.clear, barColor.opacity(0.95)],
                           startPoint: .center, endPoint: .bottom)
                .frame(width: cardWidth, height: cardHeight)
                .allowsHitTesting(false)

            bottomBar(meta)
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.1)))
        .contentShape(Rectangle())
        .onTapGesture { Task { await loader.controller?.toggle() } }
        .contextMenu {
            openButton
            Button { copyLink() } label: { Label("Copy Link", systemImage: "link") }
            ShareLink(item: link.url) { Label("Share…", systemImage: "square.and.arrow.up") }
        }
    }

    /// A Liquid Glass capsule chip with a hairline border, used for the footer
    /// action buttons.
    @ViewBuilder
    private func glassChip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 4) { content() }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .glassEffect(.regular.interactive(), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.4), lineWidth: 1))
            .contentShape(Capsule())
    }

    /// Copies the Apple Music link to the system pasteboard.
    private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
    }

    private func bottomBar(_ meta: AppleMusicMetadata) -> some View {
        let playing = loader.controller?.isPlaying == true
        return VStack(alignment: .leading, spacing: 4) {
            // Title spans the full card width here (parent VStack), so it isn't
            // squeezed by the play button — and a smaller font fits more of the
            // name.
            Text(meta.title)
                .font(.system(size: 14, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(.white)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meta.artist).font(.system(size: 13)).lineLimit(1).opacity(0.92)
                    // Two Liquid Glass chips below the artist:  Music (opens the
                    // Apple Music app) and a copy-link button. Each uses
                    // `.highPriorityGesture` so its tap wins over the card's play
                    // gesture.
                    HStack(spacing: 6) {
                        glassChip {
                            Image(systemName: "apple.logo").font(.system(size: 11))
                            Text("Music").font(.system(size: 13, weight: .medium))
                        }
                        .highPriorityGesture(TapGesture().onEnded { openURL(link.url) })

                        glassChip {
                            Image(systemName: "link").font(.system(size: 12, weight: .medium))
                        }
                        .highPriorityGesture(TapGesture().onEnded { copyLink() })
                    }
                    .padding(.top, 2)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 8)
                // Clear Apple Liquid Glass play/pause button with a pink glyph. The
                // whole-card tap drives playback (preview); this is the affordance.
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(applePink)
                    .frame(width: 44, height: 44)
                    .liquidGlass(in: Circle(), interactive: true, clear: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Apple Liquid Glass footer — the clear (more transparent) variant so the
        // artwork shows through more; material fallback on pre-macOS 26.
        .liquidGlass(in: Rectangle(), clear: true)
    }

    private var skeleton: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.gray.opacity(0.18))
            .frame(width: cardWidth, height: cardHeight)
            .overlay(ProgressView())
    }

    private var failedCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note").font(.largeTitle).foregroundStyle(applePink)
            Text("Apple Music").font(.headline).foregroundStyle(.white)
            openButton
        }
        .frame(width: cardWidth, height: cardHeight)
        .background(LinearGradient(colors: [Color(white: 0.18), Color(white: 0.1)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu { openButton }
    }

    /// Opens the music.apple.com universal link, which macOS routes to the native
    /// Music app. (`openURL` reliably performs the open; `Button(intent:)` with a
    /// system `OpenURLIntent` did not fire here.)
    private var openButton: some View {
        Button {
            openURL(link.url)
        } label: {
            Label("Open in Apple Music", systemImage: "arrow.up.forward.app")
                .foregroundStyle(applePink)
        }
        .buttonStyle(.glass)
        .tint(applePink)
    }

    /// Loads the artwork and computes the bottom-bar tint entirely off the main
    /// actor (the CoreImage average render can grow with artwork resolution).
    private func loadArtwork(_ url: URL) async -> (image: NSImage, barColor: Color)? {
        await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url), let img = NSImage(data: data) else { return nil }
            let color = img.averageColor.map(Color.init(nsColor:)) ?? Color(white: 0.16)
            return (img, color)
        }.value
    }
}

extension NSImage {
    /// Average color of the artwork's lower region — used to tint the card's
    /// bottom bar so it blends with the image (CIImage origin is bottom-left, so
    /// the lower 45% sits directly behind the bar).
    var averageColor: NSColor? {
        guard let tiff = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let cg = bitmap.cgImage else { return nil }
        let ci = CIImage(cgImage: cg)
        let e = ci.extent
        let region = CGRect(x: e.origin.x, y: e.origin.y, width: e.width, height: e.height * 0.45)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci,
            kCIInputExtentKey: CIVector(cgRect: region)
        ]), let output = filter.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        ctx.render(output, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255,
                       blue: CGFloat(px[2]) / 255, alpha: 1)
    }
}

/// A muted, seamlessly looping HLS video, scaled to fill — used for Apple Music
/// animated covers.
struct LoopingVideoView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> LoopingPlayerView { LoopingPlayerView(url: url) }
    func updateNSView(_ nsView: LoopingPlayerView, context: Context) { nsView.update(url: url) }
    static func dismantleNSView(_ nsView: LoopingPlayerView, coordinator: ()) { nsView.stop() }
}

final class LoopingPlayerView: NSView {
    private let queuePlayer = AVQueuePlayer()
    private let playerLayer = AVPlayerLayer()
    private var looper: AVPlayerLooper?
    private var currentURL: URL?

    init(url: URL) {
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        queuePlayer.isMuted = true
        queuePlayer.actionAtItemEnd = .none
        playerLayer.player = queuePlayer
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
        update(url: url)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(url: URL) {
        guard url != currentURL else { return }
        currentURL = url
        let item = AVPlayerItem(url: url)
        looper = AVPlayerLooper(player: queuePlayer, templateItem: item)
        queuePlayer.play()
    }

    func stop() {
        queuePlayer.pause()
        looper?.disableLooping()
        queuePlayer.removeAllItems()
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }
}
