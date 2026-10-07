package import AppKit
package import QuickLookUI

/// A window that shows one image or file in Quick Look (ES 1.8.1): the system's own renderer over a local file,
/// with its zoom, share and full screen, and nothing of the account's credentials involved.
///
/// The window uses `QLPreviewView` rather than the shared `QLPreviewPanel`: the panel's data source and delegate
/// are unowned-unsafe references that only code in the `unsafe` islands of BB 1.6 may set (lint L2), while the
/// view takes a strong item and renders the same Quick Look content in a window of Fabric's own. The window owns
/// the file's plaintext: a decrypted temporary file of an encrypted attachment is deleted when it closes, so
/// decrypted bytes live only as long as the user looks at them (ES 1.5.6). Plain media is previewed from its
/// cache file, which stays.
package final class QuickLookWindowController: NSWindowController, NSWindowDelegate {
    /// The preview.
    package let previewView: QLPreviewView
    /// The file being shown.
    private let file: OpenedFile
    /// Told when the window closed.
    private let onClose: (QuickLookWindowController) -> Void

    /// A window for `file`, whose local URL it previews; `onClose` hears about the close after the plaintext is
    /// released.
    package init?(file: OpenedFile, onClose: @escaping (QuickLookWindowController) -> Void) {
        guard let url = file.url, let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 720, height: 540), style: .normal) else {
            return nil
        }
        self.file = file
        self.onClose = onClose
        previewView = view
        view.previewItem = PreviewItem(url: url, title: file.title)
        view.shouldCloseWithWindow = true
        let window = NSWindow(
            contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.title = file.title
        window.contentView = view
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The URL the preview shows.
    package var shownURL: URL? {
        file.url
    }

    /// Releases the plaintext and reports the close; the preview view closes itself with its window.
    package func windowWillClose(_ notification: Notification) {
        file.close()
        onClose(self)
    }
}

/// Opens images and files in Quick Look windows and keeps them alive until the user closes them.
package final class QuickLookPresenter {
    /// The windows that are open.
    private var open: [ObjectIdentifier: QuickLookWindowController] = [:]

    /// A presenter with nothing shown.
    package init() {}

    /// How many Quick Look windows are open.
    package var count: Int {
        open.count
    }

    /// Opens a window for `file`; a file with no local URL is released and not shown.
    @discardableResult
    package func show(_ file: OpenedFile) -> QuickLookWindowController? {
        let controller = QuickLookWindowController(file: file) { [weak self] closed in
            self?.open[ObjectIdentifier(closed)] = nil
        }
        guard let controller else {
            file.close()
            return nil
        }
        open[ObjectIdentifier(controller)] = controller
        controller.showWindow(nil)
        return controller
    }
}

/// A Quick Look item over a local file.
///
/// Quick Look reads the item's URL and title from its own queues, so the class is not main-actor isolated: it
/// holds two immutable values and nothing else.
nonisolated private final class PreviewItem: NSObject, QLPreviewItem {
    /// The file.
    let url: URL
    /// The title the preview shows.
    let title: String

    /// An item for `url` titled `title`.
    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    /// The file's URL.
    var previewItemURL: URL? { url }
    /// The title.
    var previewItemTitle: String? { title }
}
