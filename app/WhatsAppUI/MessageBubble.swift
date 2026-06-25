import SwiftUI
import AppKit

/// A single chat bubble. Outgoing (fromMe) bubbles use the accent color and sit
/// on the right; incoming bubbles are neutral gray on the left. Plain native
/// styling — no glass, no custom colors.
struct MessageBubble: View {
    let message: Message
    /// Called when an image/sticker bubble appears without a downloaded file, so
    /// the owner can kick off an on-demand fetch.
    var onNeedMedia: () -> Void = {}

    private var isMe: Bool { message.fromMe }

    /// A YouTube video ID found in the message text, if any. YouTube links arrive
    /// as ordinary text messages (no media type), so detection is purely textual.
    private var youtubeID: String? { YouTubeLink.firstID(in: message.text) }

    /// True when the message is *nothing but* a YouTube link (ignoring surrounding
    /// whitespace). A URL contains no spaces, so a trimmed message with no internal
    /// whitespace and a detected ID is link-only — in that case we show just the
    /// floating video element. With any other text, the message keeps its normal
    /// bubble and the video floats above it.
    private var isYouTubeOnly: Bool {
        guard youtubeID != nil else { return false }
        let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.contains(where: \.isWhitespace)
    }

    /// An Apple Music link found in the message text, if any. Like YouTube,
    /// these arrive as ordinary text messages, so detection is purely textual.
    private var appleMusic: AppleMusicLink? { AppleMusicLink.first(in: message.text) }

    /// True when nothing remains after removing the Apple Music URL — the message
    /// is just the link, so the card stands alone with no caption bubble.
    private var isAppleMusicOnly: Bool {
        guard appleMusic != nil else { return false }
        return AppleMusicLink.strippingLink(from: message.text).isEmpty
    }

    /// The caption to show beneath the bubble's media. For an Apple Music message
    /// the URL is stripped out so the card replaces the link (rich-link unfurl);
    /// otherwise the raw text is shown unchanged.
    private var captionText: String {
        appleMusic != nil ? AppleMusicLink.strippingLink(from: message.text) : message.text
    }

    /// The message's text when it's nothing but a single emoji (ignoring
    /// surrounding whitespace), else `nil`. WhatsApp renders these like a sticker
    /// — jumbo glyph, no bubble — so we detect them here and drop the background.
    private var singleEmoji: String? {
        guard !message.isMedia else { return nil }
        let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        guard chars.count == 1, chars[0].isEmoji else { return nil }
        return trimmed
    }

    private var isSingleEmoji: Bool { singleEmoji != nil }

    /// Media that renders without a chat bubble behind it: images, stickers,
    /// videos, location previews, link-only YouTube embeds and lone emoji float
    /// over the conversation with a transparent background (both sent and received).
    private var floatsTransparent: Bool {
        message.isRenderableImage || message.mediaType == "video" || message.mediaType == "document" || message.mediaType == "location" || message.isEvent || isYouTubeOnly || isAppleMusicOnly || isSingleEmoji
    }

    /// True when floating media (image/sticker/video/location) carries a caption.
    /// In that case the picture floats transparently as usual, but the caption is
    /// lifted out into its own colored text bubble below — matching WhatsApp,
    /// where a captioned photo's text reads inside a bubble rather than floating
    /// bare over the wallpaper. (Documents store their filename in `text`, not a
    /// caption, so they're excluded.)
    private var floatingCaption: Bool {
        guard !captionText.isEmpty else { return false }
        return message.isRenderableImage || message.mediaType == "video" || message.mediaType == "location"
    }

    var body: some View {
        HStack {
            if isMe { Spacer(minLength: 60) }
            // A YouTube video floats above the bubble as its own element. When the
            // message is link-only there's no bubble beneath it; with extra text the
            // bubble carries the message below the video.
            VStack(alignment: isMe ? .trailing : .leading, spacing: 3) {
                if let youtubeID {
                    YouTubeVideoView(videoID: youtubeID, isMe: isMe,
                                     messageID: message.id, chatJID: message.chatJID)
                }
                if let appleMusic {
                    AppleMusicView(link: appleMusic, isMe: isMe,
                                   messageID: message.id, chatJID: message.chatJID)
                }
                bubble
                // A captioned photo/video floats above its own caption bubble,
                // which carries the text and timestamp on a colored fill.
                if floatingCaption {
                    captionBubble
                }
            }
            if !isMe { Spacer(minLength: 60) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 1)
    }

    /// The chat bubble proper: any non-YouTube media, the message text and the
    /// timestamp, with the rounded background fill (transparent for floating
    /// media / link-only messages). For a link-only message this collapses to just
    /// the timestamp beneath the floating video.
    private var bubble: some View {
        VStack(alignment: isMe ? .trailing : .leading, spacing: 3) {
            if message.isRenderableImage {
                imageContent
            } else if message.mediaType == "audio" {
                audioContent
            } else if message.mediaType == "document" {
                FileDownloadView(message: message, isMe: isMe)
            } else if message.mediaType == "video" {
                VideoMessageView(message: message, isMe: isMe)
            } else if message.mediaType == "location" {
                LocationMessageView(message: message, isMe: isMe)
            } else if message.isEvent {
                EventMessageView(message: message, isMe: isMe)
            } else if message.text.isEmpty && message.isMedia {
                mediaPlaceholder
            }
            // The document card shows its own filename, and a link-only message's
            // text is just the URL the video already represents — skip both as a
            // caption line.
            if let emoji = singleEmoji {
                emojiSticker(emoji)
            } else if !captionText.isEmpty && !floatingCaption && message.mediaType != "document" && !isYouTubeOnly && !message.isEvent {
                Text(captionText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The timestamp rides with the caption bubble when there is one;
            // otherwise it sits at the foot of this bubble.
            if !floatingCaption {
                Text(Fmt.time(message.date))
                    .font(.caption2)
                    .foregroundStyle(isMe && !floatsTransparent ? Color.white.opacity(0.8) : Color.secondary)
            }
        }
        .padding(.horizontal, floatsTransparent ? 0 : 10)
        .padding(.vertical, floatsTransparent ? 0 : 6)
        // Round the bubble's glass surface directly rather than clipping the
        // whole stack — clipping would crop floating media (e.g. a video that
        // grows past its frame while playing). Floating media self-clips.
        .glassBubble(
            in: RoundedRectangle(cornerRadius: floatsTransparent ? 0 : 10, style: .continuous),
            tint: bubbleTint,
            transparent: floatsTransparent
        )
        .foregroundStyle(isMe && !floatsTransparent ? Color.white : Color.primary)
    }

    /// Glass tint for the bubble surface: the dark-green accent for outgoing
    /// (user-sent) messages, and a neutral (untinted) glass for incoming ones.
    /// nil for floating media, which renders with no surface.
    private var bubbleTint: Color? {
        if floatsTransparent { return nil }
        return isMe ? Theme.outgoingBubble : nil
    }

    /// The standalone caption bubble shown beneath a captioned photo/video: the
    /// caption text and timestamp on the same colored fill an ordinary text
    /// message uses (accent gradient outgoing, neutral incoming).
    private var captionBubble: some View {
        VStack(alignment: isMe ? .trailing : .leading, spacing: 3) {
            Text(captionText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(Fmt.time(message.date))
                .font(.caption2)
                .foregroundStyle(isMe ? Color.white.opacity(0.8) : Color.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassBubble(
            in: RoundedRectangle(cornerRadius: 10, style: .continuous),
            tint: isMe ? Theme.outgoingBubble : nil,
            transparent: false
        )
        .foregroundStyle(isMe ? Color.white : Color.primary)
    }

    /// A lone-emoji message rendered sticker-style: an SF Symbol when there's a
    /// practical counterpart (e.g. ✅ → a green `checkmark.square.fill`, 👂 →
    /// `ear`), otherwise the jumbo emoji glyph itself.
    @ViewBuilder
    private func emojiSticker(_ emoji: String) -> some View {
        if let glyph = EmojiSymbol.match(emoji) {
            Image(systemName: glyph.symbol)
                .font(.system(size: 52))
                .symbolRenderingMode(glyph.multicolor ? .multicolor : .monochrome)
                .foregroundStyle(glyph.tint ?? Color.primary)
                .accessibilityLabel(emoji)
        } else {
            Text(emoji)
                .font(.system(size: 60))
                .textSelection(.enabled)
        }
    }

    /// Inline image or sticker. Shows the downloaded picture once the engine has
    /// fetched it, or a placeholder while the download is still in flight.
    @ViewBuilder
    private var imageContent: some View {
        if let url = message.mediaURL {
            InlineImageView(url: url, isSticker: message.mediaType == "sticker")
        } else {
            downloadingPlaceholder
                .task { onNeedMedia() }
        }
    }

    /// Voice-note / audio message. `AudioMessageView` shows a download control
    /// when the file isn't on disk yet and the full player once it is, so the
    /// bubble just hands it the message.
    private var audioContent: some View {
        AudioMessageView(message: message, isMe: isMe)
    }

    private var downloadingPlaceholder: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Image(systemName: iconForMedia)
            Text(message.mediaType.capitalized)
                .font(.callout)
        }
        .frame(minWidth: 120, minHeight: 80)
    }

    private var mediaPlaceholder: some View {
        HStack(spacing: 6) {
            Image(systemName: iconForMedia)
            Text(message.mediaType.capitalized)
                .font(.callout)
        }
    }

    private var iconForMedia: String {
        switch message.mediaType {
        case "image": return "photo"
        case "video": return "video"
        case "audio": return "waveform"
        case "sticker": return "face.smiling"
        case "location": return "mappin.and.ellipse"
        case "contact": return "person.crop.circle"
        default: return "paperclip"
        }
    }
}

/// Loads a downloaded image/sticker from disk off the main thread and caches the
/// decoded result, so scrolling doesn't re-decode the same file repeatedly.
struct InlineImageView: View {
    let url: URL
    let isSticker: Bool
    @State private var image: NSImage?

    private var maxWidth: CGFloat { isSticker ? 140 : 260 }
    private var maxHeight: CGFloat { isSticker ? 140 : 320 }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    // Double-click opens the system Quick Look preview.
                    .onTapGesture(count: 2) { QuickLookService.shared.toggle(url) }
                    // Drag the image file out to Finder/Desktop.
                    .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                    .contextMenu { contextMenuItems }
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: isSticker ? 120 : 160, height: 100)
            }
        }
        .task(id: url.path) { await load() }
    }

    private func load() async {
        let key = url.path as NSString
        if let cached = InlineImageCache.shared.object(forKey: key) {
            image = cached
            return
        }
        let path = url.path
        let loaded = await Task.detached(priority: .utility) {
            NSImage(contentsOfFile: path)
        }.value
        guard let loaded else { return }
        InlineImageCache.shared.setObject(loaded, forKey: key)
        image = loaded
    }

    /// Right-click menu mirroring the document card: preview, reveal, copy and
    /// share the image file.
    @ViewBuilder
    private var contextMenuItems: some View {
        Button("Quick Look") { QuickLookService.shared.toggle(url) }
        Button("Open") { NSWorkspace.shared.open(url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Divider()
        Button("Copy") { copyImage() }
        ShareLink("Share…", item: url)
    }

    /// Copies the picture to the pasteboard — both the decoded image (for pasting
    /// into editors) and the file URL (for pasting into Finder).
    private func copyImage() {
        NSPasteboard.general.clearContents()
        var objects: [NSPasteboardWriting] = [url as NSURL]
        if let image { objects.insert(image, at: 0) }
        NSPasteboard.general.writeObjects(objects)
    }
}

/// Process-wide decoded-image cache keyed by file path.
enum InlineImageCache {
    static let shared = NSCache<NSString, NSImage>()
}

extension Character {
    /// True when this character renders as an emoji. The scalar-value floor
    /// excludes ASCII digits and `#`/`*`, which carry the `isEmoji` property but
    /// only become emoji when combined with a variation selector (count > 1).
    var isEmoji: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return scalar.properties.isEmoji && (scalar.value >= 0x203C || unicodeScalars.count > 1)
    }
}
