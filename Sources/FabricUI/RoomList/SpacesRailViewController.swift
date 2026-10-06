package import AppKit
internal import FabricCore
package import FabricPresentation
package import FabricStore
internal import FabricStrings
internal import FabricSync

/// The spaces rail (ES 1.8.2): "Home" and the joined top-level spaces, one row each, in a fixed-height table that
/// updates once per frame through its live query. Choosing a row filters the room list to that space, or to every
/// room for Home.
///
/// ```swift
/// let rail = SpacesRailViewController(scheduler: scheduler, reader: pool, feed: feed, locale: locale) { list.setFilter($0) }
/// ```
package final class SpacesRailViewController: NSViewController, FrameClient {
    /// The rail's row height.
    package static let rowHeight: CGFloat = 44

    /// The live query.
    private let query: LiveQuery<SpacesRailDefinition>
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale titles are formatted in.
    private let locale: Locale
    /// Where a chosen filter goes.
    private let choose: (RoomListFilter) -> Void
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The table.
    package let table = RoomListTableView(identifier: "spaces")
    /// The spaces the table shows, after Home.
    package private(set) var displayed: [SpaceRailItem] = []
    /// The spaces the last application brought, waiting for the frame.
    private var target: [SpaceRailItem] = []
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// A rail reading `reader`'s snapshots on `feed`'s commits, applying at `scheduler`'s frames.
    package init(scheduler: any FrameScheduling, reader: any SnapshotReading, feed: ChangeFeed, locale: Locale, choose: @escaping (RoomListFilter) -> Void) {
        self.scheduler = scheduler
        self.locale = locale
        self.choose = choose
        query = LiveQuery(definition: SpacesRailDefinition(), parameters: SpacesRailParameters(locale: locale), reader: reader, feed: feed, scheduler: scheduler)
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the table and starts the query.
    package override func loadView() {
        scrollView.hasVerticalScroller = false
        scrollView.documentView = table
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L10n.spacesRailLabel())
        view = scrollView
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// Applies the spaces that arrived.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        guard target != displayed else {
            return
        }
        let diff = ListDiffer.diff(from: displayed, to: target)
        let plan = TableUpdatePlan(from: [RailRow.home] + displayed.map { .space($0.id) }, to: [RailRow.home] + target.map { .space($0.id) }, diff: shifted(diff))
        displayed = target
        table.beginUpdates()
        plan.apply(to: table)
        table.endUpdates()
        table.reloadData(forRowIndexes: IndexSet(plan.updates), columnIndexes: IndexSet(integer: 0))
    }

    /// Takes one application of the query.
    private func applied(_ application: QueryApplication<SpacesRailOutput>) {
        guard case .output(let output, _) = application else {
            return
        }
        target = output.items
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }

    /// `diff` with every position moved one down, past the Home row.
    private func shifted(_ diff: ListDiff) -> ListDiff {
        ListDiff(
            removals: diff.removals.map { $0 + 1 }, insertions: diff.insertions.map { $0 + 1 },
            moves: diff.moves.map { ListMove(from: $0.from + 1, to: $0.to + 1) }, updates: diff.updates.map { $0 + 1 })
    }

    /// The title of the row at `row`.
    package func title(at row: Int) -> String? {
        if row == 0 {
            return L10n.spacesRailHome()
        }
        return displayed.indices.contains(row - 1) ? RoomListText.title(displayed[row - 1].title, locale: locale) : nil
    }
}

/// The rail's data and row views.
extension SpacesRailViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// Home and the spaces.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count + 1
    }

    /// A row with the space's initial and its title as label.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard let title = title(at: row) else {
            return nil
        }
        let view = tableView.makeView(withIdentifier: SpaceRailRowView.reuseIdentifier, owner: nil) as? SpaceRailRowView ?? SpaceRailRowView()
        view.show(title: title)
        return view
    }

    /// Rows have no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// Choosing Home shows every room; choosing a space shows its rooms.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        if row == 0 {
            choose(.all)
        } else if displayed.indices.contains(row - 1) {
            choose(.space(displayed[row - 1].id))
        }
    }
}

/// One rail row: the space's initial in a rounded square, its title as accessibility label.
final class SpaceRailRowView: NSTableRowView {
    /// The reuse identifier.
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("spaces.row")

    /// The initial.
    private let avatar = InitialAvatarView()
    /// The title read by VoiceOver.
    private var title = ""

    /// An empty row.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        addSubview(avatar)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `title`.
    func show(title: String) {
        self.title = title
        avatar.show(initial: String(title.prefix(1)))
        needsLayout = true
    }

    /// Centres the avatar.
    override func layout() {
        super.layout()
        let side: CGFloat = 32
        avatar.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }

    /// The space's title.
    override func accessibilityLabel() -> String? {
        title
    }
}

/// A rail row's identity: Home or a space.
nonisolated private enum RailRow: Hashable {
    /// Home.
    case home
    /// A space.
    case space(RoomId)
}
