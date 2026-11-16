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
///     ThreadListModel(room: room, own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, history: threads, events: loader,
///         clock: time.continuous))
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

    /// The text of a thread's row: its root, its reply count, and whether it has unread replies.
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
        let unread = ThreadUnreadWords.of(item.unread)
        return unread.isEmpty ? "\(root)\n\(replies)" : "\(root)\n\(replies) · \(unread)"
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
        let item = displayed[row]
        let words = text(of: item)
        let label = NSTextField(wrappingLabelWithString: words)
        // A thread with unread replies reads bold, as Slack's unread threads do.
        label.font = item.unread == .read ? Self.textFont : FabricFont.font(size: 15, weight: .bold, design: .standard)
        label.textColor = FabricColor.color(.bodyText)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.hideFromVoiceOver()
        // The cell holds the words and the element VoiceOver reads and presses (`RowPressTarget`): AppKit serves the
        // cell itself as the row's cell, whose press answers failure out of process although it acts.
        let cell = NSView()
        label.frame = cell.bounds
        label.autoresizingMask = [.width, .height]
        cell.addSubview(label)
        let target = RowPressTarget()
        target.install(in: cell)
        target.role = .cell
        let spoken = words.replacingOccurrences(of: "\n", with: ", ")
        target.read = { spoken }
        let thread = item.id
        target.press = { [weak self] in
            guard self != nil else {
                return false
            }
            // The thread opens on the main queue's next turn, once the press has answered.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let index = self.displayed.firstIndex(where: { $0.id == thread }) else {
                        return
                    }
                    self.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                }
            }
            return true
        }
        return cell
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
