package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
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
    package let entries: [MediaItem]
    /// The file shown.
    package private(set) var index: Int

    /// The series of `entries` showing the one at `index`; nil when there is no file there.
    package init?(entries: [MediaItem], index: Int) {
        guard entries.indices.contains(index) else {
            return nil
        }
        self.entries = entries
        self.index = index
    }

    /// The file shown.
    package var current: MediaItem {
        entries[index]
    }

    /// Drops the deleted entries, keeping the selected file or its closest surviving neighbour.
    package func removing(_ events: Set<EventId>) -> QuickLookSeries? {
        let kept = entries.filter { !events.contains($0.id) }
        let before = entries.prefix(index).filter { !events.contains($0.id) }.count
        return QuickLookSeries(entries: kept, index: min(before, kept.count - 1))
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

/// A document series backed by the same native Quick Look renderer as the single-file presenter.
package final class QuickLookSeriesWindowController: NSWindowController, NSWindowDelegate {
    /// The selected item and its neighbors.
    package private(set) var series: QuickLookSeries
    /// The component hosting the system renderer.
    package let pane: DocumentPreviewPane
    /// The system preview.
    package let preview: QLPreviewView
    /// The plaintext shown by Quick Look.
    private var shown: OpenedFile?
    /// Fetches the selected file again when requested.
    package typealias Open = @MainActor (MediaItem, @escaping @MainActor (MediaViewerProgress) -> Void) async -> Result<OpenedFile, MediaOpenFailure>
    private let open: Open
    /// The fetch and the delay before progress is drawn.
    private let tasks: ModelTasks
    /// The current selection's load. Old results and old Retry buttons cannot replace it.
    private var generation: UInt64 = 0
    /// Informs the account owner of a load outcome.
    private let onOpened: () -> Void
    /// Reports the failure to the owner.
    private let onFailure: (MediaOpenFailure) -> Void
    /// Reports when the user retries the current file.
    private let onRetry: () -> Void
    /// Told when the window closes.
    private let onClose: (QuickLookSeriesWindowController) -> Void
    /// The account's clock also drives the standard loading grace period.
    private let clock: any InstantClock

    /// Fetch the selected file and keep its progress and recovery in this window.
    package init?(
        series: QuickLookSeries, time: TimeSource = .system, open: @escaping Open,
        onOpened: @escaping () -> Void = {},
        onFailure: @escaping (MediaOpenFailure) -> Void = { _ in },
        onRetry: @escaping () -> Void = {},
        onClose: @escaping (QuickLookSeriesWindowController) -> Void
    ) {
        guard let view = QLPreviewView(frame: NativeMediaPreviewWindow.Kind.quickLook.frame, style: .normal) else {
            return nil
        }
        self.series = series
        self.open = open
        self.onOpened = onOpened
        self.onFailure = onFailure
        self.onRetry = onRetry
        self.onClose = onClose
        clock = TimeSourceInstantClock(time)
        tasks = ModelTasks(taskActivity: time.activity)
        preview = view
        view.shouldCloseWithWindow = true
        pane = DocumentPreviewPane(preview: view, waiting: L10n.mediaOpeningFile()) {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        let window = NativeMediaPreviewWindow(.quickLook, title: series.current.shownName, content: pane)
        super.init(window: window)
        window.delegate = self
        window.onKey = { [weak self] event in self?.handle(event) ?? false }
        load()
    }

    /// Controllers are built in code.
    required init?(coder: NSCoder) { nil }

    /// A loading or unavailable document never supplies bytes to the renderer.
    package var shownURL: URL? { shown?.url }

    /// Reopening the same document keeps its download or reading position.
    /// Use the neighbours of the list the person most recently opened it from.
    func resume(_ requested: QuickLookSeries) -> Bool {
        let item = requested.current
        guard series.current.id == item.id, series.current.media == item.media, series.current.shownName == item.shownName else {
            return false
        }
        series = requested
        return true
    }

    /// Step one item without leaving the previous file under a new title.
    package func step(_ way: QuickLookStep) {
        if series.step(way) {
            load()
        }
    }

    /// Keeps the current preview unless that document was removed. Closes when the series is empty.
    package func remove(_ events: Set<EventId>) {
        guard series.entries.contains(where: { events.contains($0.id) }) else { return }
        guard let remaining = series.removing(events) else {
            window?.close()
            return
        }
        let selectionChanged = series.current.id != remaining.current.id
        series = remaining
        if selectionChanged { load() }
    }

    /// Change the title and clear the preceding content in the same turn.
    private func load() {
        generation &+= 1
        let request = generation
        tasks.cancelAll()
        clearPreview()
        let entry = series.current
        window?.title = entry.shownName
        pane.update(.loading(showProgress: false))
        let deadline = clock.now().advanced(by: MotionToken.loadingDelay.duration)
        let progress = tasks.spawnCancellable { [weak self, clock] in
            try? await clock.sleep(until: deadline)
            guard !Task.isCancelled, let self, self.generation == request else {
                return
            }
            self.pane.update(.loading(showProgress: true))
        }
        tasks.spawn { [weak self, open] in
            defer { progress.cancel() }
            let result = await open(entry) { [weak self] progress in
                guard let self, self.generation == request else { return }
                switch progress {
                case .waiting: self.pane.progressBar.progress = nil
                case .downloading(let fraction): self.pane.progressBar.progress = fraction
                case .finishing: self.pane.progressBar.progress = 1
                }
            }
            guard let self, self.generation == request else {
                if case .success(let file) = result { file.close() }
                return
            }
            switch result {
            case .success(let file):
                guard let url = file.url else {
                    file.close()
                    self.failed(.notAFile, generation: request)
                    return
                }
                self.shown = file
                self.preview.previewItem = PreviewItem(url: url, title: entry.shownName)
                self.pane.update(.ready)
                self.onOpened()
            case .failure(let error):
                self.failed(error, generation: request)
            }
        }
    }

    /// Shows the error in the preview and scopes Retry to the selected document.
    private func failed(_ failure: MediaOpenFailure, generation request: UInt64) {
        let action = StateAction.tryAgain { [weak self] in
            guard let self, self.generation == request else { return }
            self.onRetry()
            self.load()
        }
        let state = TextStateView(
            title: nil, body: failure.explanation, actions: failure.mayHelpToRetry ? [action] : [],
            appearance: DesignAppearance(pane.effectiveAppearance))
        pane.showFailure(state)
        onFailure(failure)
    }

    /// Release decrypted plaintext only after the native renderer no longer refers to the item.
    private func clearPreview() {
        preview.previewItem = nil
        shown?.close()
        shown = nil
    }

    /// Cancel in-flight requests and report the close.
    package func windowWillClose(_ notification: Notification) {
        generation &+= 1
        tasks.cancelAll()
        clearPreview()
        pane.update(.loading(showProgress: false))
        onClose(self)
    }
    /// Arrows page. Escape and Space close the series.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.specialKey {
        case .leftArrow? where series.entries.count > 1: step(.previous)
        case .rightArrow? where series.entries.count > 1: step(.next)
        default:
            guard event.keyCode == 53 || event.charactersIgnoringModifiers == " " else {
                return false
            }
            if event.keyCode != 53, window?.firstResponder is NSButton { return false }
            window?.performClose(nil)
        }
        return true
    }
}

/// A Quick Look item over a local file.
///
/// Quick Look reads the item's URL and title from its own queues, so the class is not main-actor isolated: it
/// holds two immutable values and nothing else.
nonisolated final class PreviewItem: NSObject, QLPreviewItem {
    /// The file.
    let url: URL
    let title: String

    /// An item for `url` titled `title`.
    init(url: URL, title: String) {
        self.url = url
        self.title = title
    }

    var previewItemURL: URL? { url }
    var previewItemTitle: String? { title }
}
