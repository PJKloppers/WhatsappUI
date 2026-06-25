import Foundation
import AVFoundation
import SwiftOGG

// MARK: - Recorder
//
// Drives a single microphone recording for a voice note. macOS has no Opus
// encoder, so we record AAC/`.m4a` natively (AVAudioRecorder) and convert to
// Opus-in-Ogg only at send time (see `VoiceNoteEncoder`). The model publishes
// just what the composer's recording bar needs: whether it's recording, the
// elapsed time, and a short trail of recent input levels for the live waveform.

/// Records one voice note to a temporary `.m4a` file. Tap-to-start, then
/// `finish()` to keep the file or `cancel()` to discard it. A `MainActor`
/// `ObservableObject` so the composer can bind to it directly.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    /// True from `start()` until `finish()`/`cancel()`.
    @Published private(set) var isRecording = false
    /// Seconds elapsed since recording began, updated a few times a second.
    @Published private(set) var elapsed: TimeInterval = 0
    /// A rolling window of recent input levels (0…1), newest last, for the live
    /// waveform drawn in the recording bar.
    @Published private(set) var levels: [CGFloat] = []

    private var recorder: AVAudioRecorder?
    private var url: URL?
    private var ticker: Timer?

    /// Number of level bars kept for the live waveform.
    private static let maxLevels = 48

    /// Requests microphone access (triggering the system prompt on first use) and
    /// starts recording to a fresh temp file. Returns false if access is denied or
    /// the recorder can't start.
    func start() async -> Bool {
        guard !isRecording else { return true }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else { return false }

        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicenote-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        // Mono AAC at a speech-friendly rate — small files that convert cleanly to
        // Opus and match how WhatsApp voice notes are captured.
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        guard let rec = try? AVAudioRecorder(url: dest, settings: settings) else { return false }
        rec.delegate = self
        rec.isMeteringEnabled = true
        guard rec.record() else { return false }

        recorder = rec
        url = dest
        isRecording = true
        elapsed = 0
        levels = []
        startTicker()
        return true
    }

    /// Stops recording and returns the recorded file plus its rounded length in
    /// seconds, or nil if nothing usable was captured.
    func finish() -> (url: URL, seconds: Int)? {
        guard isRecording, let recorder, let url else { teardown(); return nil }
        let seconds = max(1, Int(recorder.currentTime.rounded()))
        recorder.stop()
        teardown()
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, seconds)
    }

    /// Stops recording and deletes the partial file.
    func cancel() {
        recorder?.stop()
        if let url { try? FileManager.default.removeItem(at: url) }
        teardown()
    }

    private func teardown() {
        stopTicker()
        recorder = nil
        url = nil
        isRecording = false
        elapsed = 0
        levels = []
    }

    private func startTicker() {
        stopTicker()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Polls the recorder for elapsed time and the current input level, mapping
    /// the dBFS power reading onto a 0…1 bar height.
    private func sample() {
        guard let recorder, recorder.isRecording else { return }
        recorder.updateMeters()
        elapsed = recorder.currentTime
        let power = recorder.averagePower(forChannel: 0)          // ~ -160…0 dBFS
        let norm = CGFloat(max(0, (power + 60) / 60))             // floor at -60 dB
        levels.append(min(1, norm))
        if levels.count > Self.maxLevels { levels.removeFirst(levels.count - Self.maxLevels) }
    }
}

// MARK: - Encoder

/// Turns a recorded `.m4a` into the artefacts the engine needs to send a voice
/// note: an Opus-in-Ogg file, the clip length, and a 64-sample waveform. All
/// work is synchronous and CPU-bound — call it off the main thread.
enum VoiceNoteEncoder {
    struct Prepared {
        let oggURL: URL
        let seconds: Int
        /// 64 amplitude samples, each 0–100, for `AudioMessage.Waveform`.
        let waveform: [UInt8]
    }

    enum EncodeError: LocalizedError {
        case conversionFailed(String)
        var errorDescription: String? {
            switch self {
            case .conversionFailed(let m): return "Couldn't encode voice note: \(m)"
            }
        }
    }

    /// Converts `m4aURL` to a sibling `.ogg` (Opus) and derives its waveform from
    /// the original `.m4a` (which AVFoundation can decode, unlike the Opus output).
    static func prepare(m4aURL: URL, seconds: Int) throws -> Prepared {
        let oggURL = m4aURL.deletingPathExtension().appendingPathExtension("ogg")
        do {
            try OGGConverter.convertM4aFileToOpusOGG(src: m4aURL, dest: oggURL)
        } catch {
            throw EncodeError.conversionFailed(error.localizedDescription)
        }
        let waveform = Self.waveform(forFileAt: m4aURL.path)
        return Prepared(oggURL: oggURL, seconds: seconds, waveform: waveform)
    }

    /// Builds the 64-byte 0–100 waveform WhatsApp renders, reusing the app's
    /// existing amplitude extractor and falling back to a synthetic shape when the
    /// samples can't be decoded.
    private static func waveform(forFileAt path: String) -> [UInt8] {
        let amps = WaveformExtractor.amplitudes(forFileAt: path, buckets: 64)
            ?? WaveformExtractor.synthetic(seed: path, buckets: 64)
        return amps.map { UInt8(max(0, min(100, ($0 * 100).rounded()))) }
    }
}
