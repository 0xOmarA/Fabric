package import AppKit
internal import FabricCore
internal import FabricPresentation
package import QuickLookUI

/// The files Quick Look shows one at a time, from the one chosen (DESIGN.md 3.6.2, 3.6.5): a Files tab's files, the All
/// tab's Files group or the suggestions' Recent Photos. ← and → step through them; a step past either end stays.
///
/// ```swift
/// var series = try #require(QuickLookSeries(entries: files, index: 2))
/// series.step(.next)
/// ```
nonisolated package struct QuickLookSeries: Sendable, Equatable {
    /// The files, in the list's order.
    package let entries: [GalleryEntry]
    /// The file shown.
    package private(set) var index: Int

    /// The series of `entries` showing the one at `index`; nil when there is no file there.
    package init?(entries: [GalleryEntry], index: Int) {
        guard entries.indices.contains(index) else {
            return nil
        }
        self.entries = entries
        self.index = index
    }

    /// The file shown.
    package var current: GalleryEntry {
        entries[index]
    }

    /// Steps one file `way`; false at that end, where the file shown stays.
    @discardableResult
    package mutating func step(_ way: QuickLookStep) -> Bool {
        let next = way == .next ? index + 1 : index - 1
        guard entries.indices.contains(next) else {
            return false
        }
        index = next
        return true
    }
}

/// A step through a Quick Look series.
nonisolated package enum QuickLookStep: Sendable, Equatable {
    /// The file before.
    case previous
    /// The file after.
    case next
}

/// One Quick Look window over a series (3.6.2, 3.6.5): the system's own renderer over the shown file's local original,
/// which ← and → replace with the file before or after. Each step fetches its original through `open`; the original
/// shown before is released as the next shows, so a decrypted temporary file lives only while it is looked at
/// (ES 1.5.6), as `QuickLookWindowController` keeps it for one file.
package final class QuickLookSeriesWindowController: NSWindowController, NSWindowDelegate {
    /// The series.
    package private(set) var series: QuickLookSeries
    /// The preview.
    private let preview: QLPreviewView
    /// The file shown, released when the next shows or the window closes.
    private var shown: OpenedFile?
    /// Fetches a file's original.
    private let open: @MainActor (GalleryEntry) async -> OpenedFile?
    /// The fetches of the files opened.
    private let tasks = ModelTasks()
    /// The number of the latest fetch: a fetch that ends after a later step shows nothing.
    private var latest: UInt64 = 0
    /// Told when the window closed.
    private let onClose: (QuickLookSeriesWindowController) -> Void

    /// A window over `series`, fetching each file through `open`; `onClose` hears about the close.
    package init?(
        series: QuickLookSeries, open: @escaping @MainActor (GalleryEntry) async -> OpenedFile?, onClose: @escaping (QuickLookSeriesWindowController) -> Void
    ) {
        guard let view = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 720, height: 540), style: .normal) else {
            return nil
        }
        self.series = series
        self.open = open
        self.onClose = onClose
        preview = view
        view.shouldCloseWithWindow = true
        let window = QuickLookSeriesWindow(
            contentRect: view.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        window.contentView = view
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.onStep = { [weak self] way in self?.step(way) }
        show()
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Steps one file `way` and shows it.
    package func step(_ way: QuickLookStep) {
        guard series.step(way) else {
            return
        }
        show()
    }

    /// Fetches the file the series shows and previews it, releasing the one shown before.
    private func show() {
        let entry = series.current
        window?.title = entry.name.revealForDisplay()
        latest &+= 1
        let fetch = latest
        tasks.spawn { [weak self, open] in
            let file = await open(entry)
            guard let self, self.latest == fetch, let file, let url = file.url else {
                file?.close()
                return
            }
            self.shown?.close()
            self.shown = file
            self.preview.previewItem = SeriesPreviewItem(url: url, title: file.title)
        }
    }

    /// Releases the file shown and reports the close.
    package func windowWillClose(_ notification: Notification) {
        latest &+= 1
        tasks.cancelAll()
        shown?.close()
        shown = nil
        onClose(self)
    }
}

/// The series window: ← and → step through the files.
private final class QuickLookSeriesWindow: NSWindow {
    /// What a step does.
    var onStep: ((QuickLookStep) -> Void)?

    /// ← and → step; every other key is the window's.
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: onStep?(.previous)
        case .rightArrow?: onStep?(.next)
        default: super.keyDown(with: event)
        }
    }
}

/// A Quick Look item over a local file.
///
/// Quick Look reads the item's URL and title from its own queues, so the class is not main-actor isolated: it holds two
/// immutable values and nothing else.
nonisolated private final class SeriesPreviewItem: NSObject, QLPreviewItem {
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
