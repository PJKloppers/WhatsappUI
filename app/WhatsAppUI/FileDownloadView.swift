import SwiftUI
import AppKit
import QuickLookThumbnailing

// MARK: - File (document) bubble
//
// Renders a document/file attachment inside a chat bubble. It shows the file
// name, holds the message's identity (chat + id) so it can ask the engine to
// fetch the bytes on demand, and — once the file is on disk — lets the user drag
// it straight out to the Desktop or a Finder window. A mini progress bar pinned
// at the bottom reflects an in-flight download.

/// A document attachment with download + drag-out controls.
///
/// - `message`: the document message. `message.text` carries the file name and
///   `message.mediaURL` resolves once the file has been downloaded.
/// - `isMe`: tints controls to read on the outgoing (accent) bubble.
struct FileDownloadView: View {
    let message: Message
    var isMe: Bool = false

    @EnvironmentObject var state: AppState
    @State private var downloading = false
    @State private var failed = false

    /// The on-disk file, but only if it actually exists — guards against a stale
    /// path pointing at a file that was since removed.
    private var fileURL: URL? {
        guard let url = message.mediaURL,
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
    private var isDownloaded: Bool { fileURL != nil }

    /// Display size of the dominant page thumbnail. Portrait, sized to read like
    /// a sheet of paper standing in the conversation rather than a list-row icon.
    private static let previewSize = CGSize(width: 200, height: 250)

    var body: some View {
        let content = Group {
            if isDownloaded {
                // A page preview is available: the thumbnail leads, with the file
                // name sitting plainly below it.
                downloadedCard
            } else {
                // No preview yet: the file name lives on a glass card-like
                // element alongside a document glyph and the download control.
                placeholderCard
            }
        }
        .frame(width: Self.previewSize.width, alignment: .leading)
        .contentShape(Rectangle())
        .help("File ID: \(message.id)")

        // The whole card is a drag source and double-click opens a Quick Look
        // preview. A context menu offers the same plus Finder/copy.
        applyDragAndOpen(to: content)
            .contextMenu { contextMenuItems }
    }

    // MARK: Layouts

    /// Downloaded: the dominant page thumbnail with the file name floating in an
    /// Apple Liquid Glass capsule just below it. The capsule drifts a few points
    /// over the page as the bubble travels through the viewport — a subtle
    /// parallax — and the subtitle (status / size) sits beneath it.
    private var downloadedCard: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottom) {
                thumbnail
                fileCapsule
                    // Float just below the page's bottom edge, overlapping it
                    // slightly so the capsule reads as resting on the preview.
                    .offset(y: 16)
                    .visualEffect { content, proxy in
                        let minY = proxy.frame(in: .scrollView).minY
                        // Prominent, bounded drift relative to the scrolling page,
                        // biased upward so the capsule sweeps well over the preview.
                        let drift = max(-34.0, min(16.0, (minY - 260) * 0.12))
                        return content.offset(y: drift)
                    }
            }
            // Reserve room for the overhanging capsule (incl. its parallax range)
            // so it doesn't bleed into the next message.
            .padding(.bottom, 34)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(width: Self.previewSize.width)
    }

    /// The file name on an Apple Liquid Glass capsule that floats over the bottom
    /// of the page preview.
    private var fileCapsule: some View {
        Text(fileName)
            .lineLimit(1)
            .truncationMode(.middle)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .liquidGlass(in: Capsule(), interactive: false)
            .frame(maxWidth: Self.previewSize.width)
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }

    /// Not downloaded: a Liquid Glass card carrying the document glyph, the file
    /// name, and the download control — the file name reads on the card itself.
    private var placeholderCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.brandGreen)
                fileInfo
                Spacer(minLength: 4)
                cardControl
            }
            .padding(12)
            // Mini progress bar sits at the foot of the card while downloading.
            if downloading {
                MiniProgressBar(active: true, tint: Theme.brandGreen)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .frame(width: Self.previewSize.width, alignment: .leading)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// File name + subtitle. Used below the thumbnail when downloaded, and inside
    /// the glass card otherwise.
    private var fileInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fileName)
                .lineLimit(2)
                .font(.callout.weight(.medium))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Thumbnail

    /// The dominant page preview shown once the file is on disk — the real Quick
    /// Look page (a PDF's first page, etc.). A Quick Look control floats in the
    /// bottom-trailing corner.
    private var thumbnail: some View {
        ZStack(alignment: .topTrailing) {
            if let url = fileURL {
                FileThumbnail(url: url, displaySize: Self.previewSize)
            }
            thumbnailControl
                .padding(8)
        }
    }

    // MARK: Context menu

    @ViewBuilder
    private var contextMenuItems: some View {
        if isDownloaded {
            Button("Quick Look") { quickLook() }
            Button("Open") { openInDefaultApp() }
            Button("Show in Finder") { revealInFinder() }
            Divider()
            if let url = fileURL {
                ShareLink("Share…", item: url)
            }
            Button("Copy") { copyFile() }
        } else {
            Button(failed ? "Retry Download" : "Download") {
                Task { await runDownload() }
            }
        }
        Divider()
        Button("Copy File ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(message.id, forType: .string)
        }
    }

    // MARK: Controls

    /// Quick Look control overlaid on the page thumbnail, on an Apple Liquid
    /// Glass disc so it floats over the page like a native control.
    private var thumbnailControl: some View {
        Button { quickLook() } label: {
            Image(systemName: "eye.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.brandGreen)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: Circle(), interactive: true)
        .help("Quick Look")
    }

    /// Download / retry / progress control shown inside the glass placeholder
    /// card, tinted to read against the glass.
    @ViewBuilder
    private var cardControl: some View {
        if downloading {
            ProgressView().controlSize(.small)
        } else {
            Button { Task { await runDownload() } } label: {
                Image(systemName: failed ? "arrow.clockwise.circle.fill" : "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.brandGreen)
            }
            .buttonStyle(.plain)
            .help(failed ? "Download failed — tap to retry" : "Download")
        }
    }

    /// Attaches drag-out + double-click Quick Look, but only when the file exists.
    /// The drag image is just the file thumbnail (not the whole card), so the
    /// cursor carries a small page preview like Finder.
    @ViewBuilder
    private func applyDragAndOpen<V: View>(to view: V) -> some View {
        if let url = fileURL {
            view
                .onTapGesture(count: 2) { quickLook() }
                .onDrag {
                    NSItemProvider(contentsOf: url) ?? NSItemProvider()
                } preview: {
                    dragPreview(url)
                }
        } else {
            view
        }
    }

    /// The image that follows the cursor while dragging: the file's actual
    /// thumbnail (e.g. the PDF's first page). Pulled synchronously from the cache
    /// the card already populated, so the drag image isn't the placeholder glyph
    /// that a freshly-loaded `FileThumbnail` would briefly show.
    @ViewBuilder
    private func dragPreview(_ url: URL) -> some View {
        if let cached = FileThumbnailCache.shared.object(forKey: FileThumbnailCache.key(url, FileThumbnail.size)) {
            Image(nsImage: cached)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: FileThumbnail.size.width, height: FileThumbnail.size.height)
        } else {
            FileThumbnail(url: url)
        }
    }

    // MARK: Labels

    private var fileName: String {
        if !message.text.isEmpty { return message.text }
        if let url = message.mediaURL { return url.lastPathComponent }
        return "Document"
    }

    private var subtitle: String {
        if downloading { return "Downloading…" }
        if failed { return "Download failed — tap to retry" }
        if isDownloaded { return "Saved" }
        return fileTypeLabel
    }

    /// A short type hint shown before download, derived from the file extension.
    private var fileTypeLabel: String {
        let ext = (fileName as NSString).pathExtension
        return ext.isEmpty ? "Document" : ext.uppercased()
    }

    // MARK: Actions

    /// Previews the file in the system Quick Look panel.
    private func quickLook() {
        guard let url = fileURL else { return }
        QuickLookService.shared.toggle(url)
    }

    /// Opens the file in its default application.
    private func openInDefaultApp() {
        guard let url = fileURL else { return }
        NSWorkspace.shared.open(url)
    }

    /// Reveals the file in a Finder window.
    private func revealInFinder() {
        guard let url = fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Copies the file itself to the pasteboard so it can be pasted elsewhere.
    private func copyFile() {
        guard let url = fileURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    private func runDownload() async {
        guard !downloading else { return }
        downloading = true
        failed = false
        let result = await state.download(message)
        downloading = false
        // On success the parent re-renders this view with a populated mediaURL,
        // flipping it into the downloaded state; nil means the fetch failed.
        failed = (result == nil)
    }
}

// MARK: - Mini progress bar

/// A thin progress bar. When `active` it shows an indeterminate sliding segment
/// (the engine's download is a single blocking call, so there's no real
/// percentage to report); otherwise it's a faint idle track.
struct MiniProgressBar: View {
    var active: Bool
    var tint: Color = .accentColor

    @State private var slide = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.18))
                if active {
                    let segment = geo.size.width * 0.35
                    Capsule()
                        .fill(tint)
                        .frame(width: segment)
                        .offset(x: slide ? geo.size.width - segment : 0)
                        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                                   value: slide)
                }
            }
        }
        .frame(height: 3)
        .onAppear { slide = active }
        .onChange(of: active) { _, now in slide = now }
    }
}

// MARK: - File thumbnail

/// Renders a Quick Look thumbnail for a file on disk — the same page preview
/// Finder shows (e.g. the first page of a PDF) — decoded off the main thread and
/// cached by path. Falls back to a document glyph until the thumbnail is ready
/// or if one can't be generated.
struct FileThumbnail: View {
    let url: URL
    /// Display (and generation) size. Defaults to the compact list-row size; the
    /// document bubble passes a larger portrait size for its dominant page
    /// preview.
    var displaySize: CGSize = FileThumbnail.size

    /// The compact default size, also used to size fallback glyphs so layouts
    /// don't shift when the preview arrives.
    static let size = CGSize(width: 40, height: 52)

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.black.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            } else {
                Image(systemName: "doc.fill")
                    .font(.system(size: max(20, displaySize.width * 0.3)))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: displaySize.width, height: displaySize.height)
        // Re-generate when either the file or the requested size changes.
        .task(id: "\(url.path)@\(Int(displaySize.width))x\(Int(displaySize.height))") { await load() }
    }

    private func load() async {
        let key = FileThumbnailCache.key(url, displaySize)
        if let cached = FileThumbnailCache.shared.object(forKey: key) {
            image = cached
            return
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: displaySize,
            scale: scale,
            representationTypes: .thumbnail
        )
        guard let rep = try? await QLThumbnailGenerator.shared
            .generateBestRepresentation(for: request) else { return }
        let nsImage = rep.nsImage
        FileThumbnailCache.shared.setObject(nsImage, forKey: key)
        image = nsImage
    }
}

/// Process-wide cache of generated file thumbnails, keyed by file path and size.
enum FileThumbnailCache {
    static let shared = NSCache<NSString, NSImage>()

    /// Cache key combining the file path with the requested thumbnail size, so a
    /// large page preview and a small drag image don't overwrite each other.
    static func key(_ url: URL, _ size: CGSize) -> NSString {
        "\(url.path)@\(Int(size.width))x\(Int(size.height))" as NSString
    }
}
