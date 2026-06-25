import AppKit
import Quartz

// MARK: - Quick Look
//
// Presents files in the system Quick Look panel — the same floating preview you
// get by pressing the space bar on a file in Finder. Used for images and PDFs/
// documents in the conversation view. Audio isn't previewed this way (it has its
// own inline player and doesn't Quick Look usefully here); audio bubbles only
// support drag-out.

/// A process-wide controller for the shared `QLPreviewPanel`. Acts as the panel's
/// data source/delegate and previews a single file at a time.
final class QuickLookService: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookService()

    private var url: NSURL?

    /// Shows `url` in the Quick Look panel. If the panel is already showing the
    /// same file, it's dismissed instead — a toggle, matching Finder's space bar.
    func toggle(_ url: URL) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, self.url == url as NSURL {
            panel.orderOut(nil)
            return
        }
        self.url = url as NSURL
        panel.dataSource = self
        panel.delegate = self
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        url == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        url
    }
}
