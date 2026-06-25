import SwiftUI
import AppKit

/// In-memory cache of loaded avatar images and known-misses, shared across rows
/// so scrolling doesn't re-fetch or re-spin.
@MainActor
final class AvatarCache {
    static let shared = AvatarCache()
    private var images: [String: NSImage] = [:]
    private var misses: Set<String> = []

    func image(for jid: String) -> NSImage? { images[jid] }
    func isMiss(_ jid: String) -> Bool { misses.contains(jid) }
    func store(_ image: NSImage, for jid: String) { images[jid] = image }
    func markMiss(_ jid: String) { misses.insert(jid) }
}

/// Circular avatar. When `remote` is set (live mode) it shows a spinner while it
/// fetches the WhatsApp profile photo, swaps in the image when it arrives, and
/// — per request — falls back to the initials/person icon if the load fails or
/// times out.
struct Avatar: View {
    let name: String
    let seed: String          // chat JID, used as the cache key + photo lookup
    var size: CGFloat = 44
    var isGroup: Bool = false
    var remote: Bool = false

    private enum Phase: Equatable { case fallback, loading, image }

    @State private var phase: Phase = .fallback
    @State private var loaded: NSImage?

    /// How long to spin before giving up and showing the icon.
    private let timeout: Duration = .seconds(6)

    var body: some View {
        ZStack {
            // The icon fallback always sits underneath.
            iconFallback
                .opacity(phase == .image ? 0 : 1)

            if phase == .loading {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(min(1, size / 44))
            }

            if phase == .image, let loaded {
                Image(nsImage: loaded)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: seed) { await load() }
    }

    private var iconFallback: some View {
        ZStack {
            Circle().fill(Color.gray.opacity(0.4))
            if isGroup {
                Image(systemName: "person.2.fill")
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
            } else {
                Text(name.initials)
                    .font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
    }

    @MainActor
    private func load() async {
        guard remote else { phase = .fallback; return }

        if let cached = AvatarCache.shared.image(for: seed) {
            loaded = cached; phase = .image; return
        }
        if AvatarCache.shared.isMiss(seed) { phase = .fallback; return }

        phase = .loading

        // Race the fetch against a timeout; whichever wins decides the phase.
        let image: NSImage? = await withTaskGroup(of: NSImage?.self) { group in
            group.addTask { await Self.fetchImage(jid: seed) }
            group.addTask { try? await Task.sleep(for: timeout); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        if Task.isCancelled { return }
        if let image {
            AvatarCache.shared.store(image, for: seed)
            loaded = image
            phase = .image
        } else {
            AvatarCache.shared.markMiss(seed)
            phase = .fallback   // timed out / no photo → icon
        }
    }

    /// Cache-first fetch of a chat's WhatsApp profile photo, for reuse outside the
    /// avatar view (e.g. to seed a new macOS contact). Returns `nil` when there is
    /// no photo.
    @MainActor
    static func profilePhoto(jid: String) async -> NSImage? {
        if let cached = AvatarCache.shared.image(for: jid) { return cached }
        if AvatarCache.shared.isMiss(jid) { return nil }
        if let img = await fetchImage(jid: jid) {
            AvatarCache.shared.store(img, for: jid)
            return img
        }
        AvatarCache.shared.markMiss(jid)
        return nil
    }

    /// Asks the engine for the photo URL (off the main thread) then downloads it.
    private static func fetchImage(jid: String) async -> NSImage? {
        let url: String? = await Task.detached { EngineBridge.shared.avatarURL(chat: jid) }.value
        guard let url, let u = URL(string: url) else { return nil }
        guard let (data, _) = try? await URLSession.shared.data(from: u),
              let img = NSImage(data: data) else { return nil }
        return img
    }
}
