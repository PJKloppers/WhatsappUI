import SwiftUI
import AVFoundation
import AppKit

// MARK: - Public view
//
// A self-contained voice-note player for a single audio message. It takes the
// downloaded file's URL (the "pointer") and owns everything needed to play it:
// a play/pause control, a real waveform decoded from the audio samples, and a
// progress fill that tracks playback. Drop it anywhere a `URL` to a playable
// audio file is available — `MessageBubble` uses it for `mediaType == "audio"`.

/// Voice-note bubble. Shows a download control until the audio is on disk, then
/// the full waveform player. Mirrors the document flow: media is fetched only
/// when the user asks for it.
///
/// - `message`: the audio message. `message.mediaURL` resolves once downloaded.
/// - `isMe`: tints controls for the outgoing (accent) vs incoming (gray) bubble.
struct AudioMessageView: View {
    let message: Message
    var isMe: Bool = false

    @EnvironmentObject var state: AppState
    @State private var downloading = false
    @State private var failed = false

    private var tint: Color { isMe ? .white : .accentColor }

    /// The audio file, only if it's actually present on disk.
    private var fileURL: URL? {
        guard let url = message.mediaURL,
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    var body: some View {
        Group {
            if let url = fileURL {
                AudioPlayerView(url: url, isMe: isMe)
            } else {
                downloadView
            }
        }
        .padding(.top, 6)
    }

    /// Compact control shown before the voice note is downloaded.
    private var downloadView: some View {
        HStack(spacing: 10) {
            Button { Task { await runDownload() } } label: {
                ZStack {
                    Circle()
                        .fill(isMe ? Color.white.opacity(0.18) : Color.accentColor.opacity(0.15))
                        .frame(width: 30, height: 30)
                    if downloading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: failed ? "arrow.clockwise" : "arrow.down")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(tint)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(failed ? "Download failed — tap to retry" : "Download voice message")

            VStack(alignment: .leading, spacing: 4) {
                Text(failed ? "Tap to retry" : "Voice message")
                    .font(.callout)
                MiniProgressBar(active: downloading, tint: tint)
                    .frame(width: 150)
            }
        }
        .frame(minWidth: 200, alignment: .leading)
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

/// Plays one audio file and visualises it as a WhatsApp-style waveform.
///
/// - `url`: local file URL of the audio to play.
/// - `isMe`: tints the control to read well on the outgoing (accent) bubble
///   versus the incoming (gray) bubble.
/// - `fallbackDuration`: shown before the file's real duration is known (and
///   used as the bar count seed when samples can't be decoded).
struct AudioPlayerView: View {
    let url: URL
    var isMe: Bool = false
    var fallbackDuration: TimeInterval? = nil

    @StateObject private var player = AudioPlayerModel()
    @State private var bars: [CGFloat] = []

    /// Number of waveform bars rendered across the track.
    private static let barCount = 44

    private var tint: Color { isMe ? .white : .accentColor }
    private var trackUnplayed: Color {
        isMe ? Color.white.opacity(0.4) : Color.secondary.opacity(0.45)
    }

    /// Fraction of the clip that has played, 0...1.
    private var progress: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(1, player.currentTime / player.duration))
    }

    var body: some View {
        HStack(spacing: 10) {
            playButton
            waveform
            timeLabel
        }
        .frame(minWidth: 200)
        .task(id: url.path) { await loadWaveform() }
        .onAppear { player.prepare(url: url) }
        .onDisappear { player.stop() }
    }

    // MARK: Controls

    private var playButton: some View {
        Button {
            // Native playback when the format is decodable; otherwise hand the
            // file to the user's default audio app (e.g. Opus/Ogg voice notes,
            // which AVFoundation can't decode on macOS).
            if player.canPlay {
                player.toggle()
            } else {
                NSWorkspace.shared.open(url)
            }
        } label: {
            Image(systemName: buttonIcon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .glassEffect(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(player.canPlay ? "Play voice message"
                             : "Open in your default audio app")
        // Drag the audio file out to Finder/Desktop. Attached to the play button
        // only, so it doesn't fight the waveform's seek gesture.
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
    }

    private var buttonIcon: String {
        if !player.canPlay { return "arrow.up.forward.app.fill" }
        return player.isPlaying ? "pause.fill" : "play.fill"
    }

    private var timeLabel: some View {
        // Counts up while playing, otherwise shows total length.
        let shown = player.isPlaying || player.currentTime > 0
            ? player.currentTime
            : (player.duration > 0 ? player.duration : (fallbackDuration ?? 0))
        return Text(Self.formatTime(shown))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(isMe ? Color.white.opacity(0.85) : .secondary)
            .frame(width: 34, alignment: .trailing)
    }

    // MARK: Waveform

    private var waveform: some View {
        GeometryReader { geo in
            let displayBars = bars.isEmpty ? Self.placeholderBars : bars
            let playedX = geo.size.width * progress
            HStack(alignment: .center, spacing: 2) {
                ForEach(displayBars.indices, id: \.self) { i in
                    let frac = (CGFloat(i) + 0.5) / CGFloat(displayBars.count)
                    let played = frac * geo.size.width <= playedX
                    Capsule()
                        .fill(played ? tint : trackUnplayed)
                        .frame(height: max(3, displayBars[i] * geo.size.height))
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { value in
                        let frac = max(0, min(1, value.location.x / geo.size.width))
                        player.seek(toFraction: Double(frac))
                    }
            )
            .animation(.linear(duration: 0.08), value: progress)
        }
        .frame(height: 30)
        .frame(maxWidth: 220)
    }

    /// Decodes the audio samples into normalised bar heights, off the main
    /// thread, falling back to a deterministic synthetic shape when the format
    /// can't be decoded (e.g. Opus) so the control still looks right.
    private func loadWaveform() async {
        if let cached = WaveformCache.shared.object(forKey: url.path as NSString) {
            bars = cached.compactMap { ($0 as? NSNumber).map { CGFloat(truncating: $0) } }
            return
        }
        let path = url.path
        let count = Self.barCount
        let samples = await Task.detached(priority: .utility) {
            WaveformExtractor.amplitudes(forFileAt: path, buckets: count)
                ?? WaveformExtractor.synthetic(seed: path, buckets: count)
        }.value
        WaveformCache.shared.setObject(samples.map { NSNumber(value: Double($0)) } as NSArray,
                                       forKey: path as NSString)
        bars = samples
    }

    /// Flat, faint bars shown for the brief moment before decoding completes.
    private static let placeholderBars: [CGFloat] =
        (0..<barCount).map { _ in 0.35 }

    private static func formatTime(_ t: TimeInterval) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let total = Int(t.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Playback model

/// Wraps `AVAudioPlayer` and publishes the bits the view needs (playing state,
/// elapsed time). A single coordinator ensures only one clip plays at a time,
/// matching WhatsApp's behaviour.
final class AudioPlayerModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// False when the file can't be decoded by AVFoundation (e.g. Opus/Ogg).
    /// The view falls back to opening such files externally.
    @Published private(set) var canPlay = true

    private var player: AVAudioPlayer?
    private var url: URL?
    private var ticker: Timer?
    /// Position requested via `seek` while paused. AVAudioPlayer can drop a
    /// `currentTime` set while idle, so we re-apply it right before `play()`.
    private var pendingSeek: TimeInterval?

    /// Loads the file so its duration is known and playback starts instantly.
    /// Safe to call repeatedly; only rebuilds when the URL changes.
    func prepare(url: URL) {
        guard self.url != url else { return }
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let p = try? AVAudioPlayer(contentsOf: url)
        p?.delegate = self
        p?.prepareToPlay()
        player = p
        duration = p?.duration ?? 0
        canPlay = p != nil
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player else { return }
        AudioPlaybackCoordinator.shared.willPlay(self)
        // Re-assert any seeked position immediately before playing — set this
        // late so AVAudioPlayer can't silently reset it to 0 from the start.
        if let target = pendingSeek {
            player.currentTime = target
            pendingSeek = nil
        }
        if player.play() {
            isPlaying = true
            startTicker()
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTicker()
    }

    /// Stops and rewinds — used when the view disappears or another clip starts.
    func stop() {
        player?.stop()
        player?.currentTime = 0
        isPlaying = false
        currentTime = 0
        pendingSeek = nil
        stopTicker()
    }

    func seek(toFraction frac: Double) {
        guard let player, duration > 0 else { return }
        let time = frac * duration
        player.currentTime = time   // takes effect live while playing
        currentTime = time
        pendingSeek = time          // and is re-applied on the next play()
    }

    private func startTicker() {
        stopTicker()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let player = self.player else { return }
            self.currentTime = player.currentTime
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    // AVAudioPlayerDelegate
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        isPlaying = false
        currentTime = 0
        player.currentTime = 0
        pendingSeek = nil
        stopTicker()
    }

    deinit { stopTicker() }
}

/// Process-wide guard so starting one voice note stops any other.
final class AudioPlaybackCoordinator {
    static let shared = AudioPlaybackCoordinator()
    private weak var current: AudioPlayerModel?

    func willPlay(_ model: AudioPlayerModel) {
        if let current, current !== model { current.pause() }
        current = model
    }
}

// MARK: - Waveform extraction

/// Turns an audio file into a small array of normalised peak amplitudes
/// (one per bar). Returns nil when the file can't be decoded.
enum WaveformExtractor {
    static func amplitudes(forFileAt path: String, buckets: Int) -> [CGFloat]? {
        let url = URL(fileURLWithPath: path)
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              (try? file.read(into: buffer)) != nil,
              let channelData = buffer.floatChannelData else { return nil }

        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return nil }
        let channels = Int(format.channelCount)
        let samplesPerBucket = max(1, frames / buckets)

        var peaks = [CGFloat](repeating: 0, count: buckets)
        for b in 0..<buckets {
            let start = b * samplesPerBucket
            let end = min(frames, start + samplesPerBucket)
            if start >= end { break }
            var peak: Float = 0
            for ch in 0..<channels {
                let data = channelData[ch]
                var i = start
                while i < end {
                    peak = max(peak, abs(data[i]))
                    i += 1
                }
            }
            peaks[b] = CGFloat(peak)
        }

        // Normalise to the loudest bar so quiet recordings still fill the track.
        let maxPeak = peaks.max() ?? 0
        guard maxPeak > 0 else { return synthetic(seed: path, buckets: buckets) }
        return peaks.map { max(0.08, $0 / maxPeak) }
    }

    /// Deterministic stand-in waveform derived from the file path, used when the
    /// real samples aren't decodable. Looks plausible and is stable per file.
    static func synthetic(seed: String, buckets: Int) -> [CGFloat] {
        var state = UInt64(abs(seed.hashValue)) | 1
        func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) % 1000) / 1000
        }
        return (0..<buckets).map { i in
            // Gentle envelope so the middle reads louder than the edges.
            let env = sin(Double(i) / Double(buckets) * .pi)
            return max(0.12, min(1, (0.3 + 0.7 * next()) * CGFloat(env) + 0.1))
        }
    }
}

/// Caches decoded waveforms by file path so scrolling doesn't re-decode.
enum WaveformCache {
    static let shared = NSCache<NSString, NSArray>()
}
