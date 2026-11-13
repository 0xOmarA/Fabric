package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricSync
internal import FabricUI

/// View › Threads (ES 1.8.2, DC 9.6): the shown room's threads, most recently active first, applied once per frame from
/// `ThreadListModel`; choosing one opens its thread in the thread card.
///
/// ```swift
/// let threads = ThreadListViewController(scheduler: scheduler, locale: locale) { root in window.openThread(root, in: conversation) }
/// threads.show(
///     ThreadListModel(room: room, own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, history: threads, events: loader))
/// ```
package final class ThreadListViewController: NSViewController, FrameClient {
    /// The row height.
    package static let rowHeight: CGFloat = 44
    /// The font of the rows and the empty line: Lato at the body's 15 pt, never the system font.
    @MainActor
    static var textFont: NSFont {
        FabricFont.font(size: 15, weight: .regular, design: .standard)
    }

    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale row texts are formatted in.
    private let locale: Locale
    /// Opens a thread by its root.
    private let open: (EventId) -> Void
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The table.
    package let table = NSTableView()
    /// The line shown while the room has no thread.
    private let status = NSTextField(wrappingLabelWithString: AppCopy.noThreads)
    /// The list shown; readable so a caller can tell how its fetch of the server's thread list stands.
    package private(set) var model: ThreadListModel?
    /// The threads the table shows.
    package private(set) var displayed: [ThreadListItem] = []
    /// Whether a frame is asked for.
    private var frameRequested = false

    /// A thread list applying at `scheduler`'s frames, opening threads through `open`.
    package init(scheduler: any FrameScheduling, locale: Locale, open: @escaping (EventId) -> Void) {
        self.scheduler = scheduler
        self.locale = locale
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the table and the status line.
    package override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("thread"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(AppCopy.threadsLabel)
        // The list lies on the card (`cardBackground` drawn by the card behind it), as Slack's Threads pane does: no
        // scroll-view or table fill of the system's, which in dark mode is a different grey from the card and its header.
        table.style = .plain
        table.backgroundColor = .clear
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.documentView = table
        status.alignment = .center
        status.font = Self.textFont
        status.textColor = FabricColor.color(.metaText)
        let container = NSView()
        container.addSubview(scrollView)
        container.addSubview(status)
        view = container
    }

    /// Frames the list and the status line.
    package override func viewDidLayout() {
        super.viewDidLayout()
        scrollView.frame = view.bounds
        status.frame = NSRect(x: 12, y: view.bounds.height / 2 - 20, width: max(view.bounds.width - 24, 0), height: 40)
    }

    /// Shows `model`'s threads.
    package func show(_ model: ThreadListModel) {
        self.model = model
        displayed = []
        table.reloadData()
        requestFrame()
    }

    /// Applies the model's threads.
    package func frame(_ tick: FrameTick) {
        frameRequested = false
        guard let model else {
            return
        }
        let content = withObservationTracking {
            model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let items: [ThreadListItem] =
            switch content {
            case .loaded(let output), .failedKeeping(let output, _): output.items
            case .loading, .failed: []
            }
        status.isHidden = !items.isEmpty
        guard items != displayed else {
            return
        }
        displayed = items
        table.reloadData()
    }

    /// The text of a thread's row: its root and its reply count.
    package func text(of item: ThreadListItem) -> String {
        let root: String =
            switch item.root {
            case .shown(let content):
                TimelineText.summary(
                    of: content, context: TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale))
            case .notShown, .blocked: AppCopy.threadRootHidden
            case .missing(.fetching): AppCopy.threadRootLoading
            case .missing(.notFound): AppCopy.threadRootNotFound
            case .missing(.forbidden): AppCopy.threadRootForbidden
            case .missing(.unavailable): AppCopy.threadRootUnavailable
            }
        let replies: String =
            switch item.replies {
            case .exact(let count): AppCopy.threadReplies(count)
            case .approximate(let count): AppCopy.threadRepliesAtLeast(count)
            }
        return "\(root)\n\(replies)"
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }
}

/// The table's rows.
extension ThreadListViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The threads shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count
    }

    /// A thread's cell: its root's text and its reply count.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let label = NSTextField(wrappingLabelWithString: text(of: displayed[row]))
        label.font = Self.textFont
        label.textColor = FabricColor.color(.bodyText)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        // The row reads the thread; the label inside it is not a second element.
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        return label
    }

    /// A thread's row: one VoiceOver element, a row named by the thread's root and reply count, which Return or a click
    /// opens.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let view = ThreadListRow()
        view.setAccessibilityLabel(text(of: displayed[row]).replacingOccurrences(of: "\n", with: ", "))
        return view
    }

    /// Choosing a thread opens it.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard displayed.indices.contains(row) else {
            return
        }
        open(displayed[row].id)
    }
}

/// A row of the thread list as VoiceOver reads it: one element of the row role, named for its thread.
final class ThreadListRow: NSTableRowView {
    /// A row that is an element.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}
