package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import SwiftUI

/// The search results in the inspector (ES 1.8.11; SEARCH-05/08/09): the newest query's hits, newest message first,
/// each room's coverage labelled beside its results, and a state line while searching, when nothing matched or when
/// the query failed. Opening a result opens an event-focused timeline through navigation.
///
/// When a searched room's older history is not stored here, a button under the results asks the server for older
/// messages (DC 14.9, `SearchModel.searchServer()`); a result only the server returned is labelled as such, and a
/// failed server page shows once on the state line while the button tries again.
///
/// Only the newest query's results ever reach the table: `SearchModel` discards answers for older sequence numbers,
/// and the controller re-reads the model at each frame.
///
/// ```swift
/// let results = SearchResultsViewController(account: key, scheduler: scheduler, locale: locale) { navigate($0) }
/// results.show(searchModel)
/// ```
package final class SearchResultsViewController: NSViewController, FrameClient {
    /// The row height.
    package static let rowHeight: CGFloat = 44

    /// The account searched.
    private let account: AccountKey
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// Where an opened result goes.
    private let open: (Destination) -> Void
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The table.
    package let table = RoomListTableView(identifier: "search")
    /// The state line.
    private let status = RowTextView()
    /// "Search older messages on the server".
    package let serverButton = NSButton(title: L10n.searchOnServer(), target: nil, action: nil)
    /// The search shown.
    private var model: SearchModel?
    /// The results the table shows.
    package private(set) var displayed: [SearchResultRow] = []
    /// The state line's text, if any.
    package private(set) var statusText: String?
    /// How the server button shows.
    package private(set) var serverOffer = ServerSearchOffer.hidden
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// Results of `account`'s searches, applied at `scheduler`'s frames, opened through `open`.
    package init(account: AccountKey, scheduler: any FrameScheduling, open: @escaping (Destination) -> Void) {
        self.account = account
        self.scheduler = scheduler
        self.open = open
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the table and the state line.
    package override func loadView() {
        scrollView.hasVerticalScroller = true
        scrollView.documentView = table
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L10n.searchResultsLabel())
        serverButton.target = self
        serverButton.action = #selector(searchServer(_:))
        serverButton.isHidden = true
        let container = NSView()
        container.addSubview(status)
        container.addSubview(scrollView)
        container.addSubview(serverButton)
        view = container
    }

    /// Frames the state line, the results and the server button.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let height: CGFloat = statusText == nil ? 0 : 22
        let button: CGFloat = serverButton.isHidden ? 0 : 36
        status.frame = NSRect(x: 0, y: view.bounds.height - height, width: view.bounds.width, height: height)
        serverButton.frame = NSRect(x: 8, y: 4, width: max(view.bounds.width - 16, 0), height: button == 0 ? 0 : 28)
        scrollView.frame = NSRect(x: 0, y: button, width: view.bounds.width, height: max(view.bounds.height - height - button, 0))
    }

    /// The server button's action.
    @objc private func searchServer(_ sender: NSButton) {
        model?.searchServer()
    }

    /// Shows `model`'s results.
    package func show(_ model: SearchModel) {
        self.model = model
        requestFrame()
    }

    /// Applies the newest results.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        guard let model else {
            return
        }
        let state = withObservationTracking {
            model.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let rows = Self.rows(of: state)
        showStatus(Self.status(of: state))
        showServerOffer(Self.serverOffer(of: state))
        guard rows != displayed else {
            return
        }
        displayed = rows
        table.reloadData()
    }

    /// The rows of a state: one per hit, with its room's coverage.
    private static func rows(of state: SearchState) -> [SearchResultRow] {
        guard case .results(let results) = state else {
            return []
        }
        return results.hits.map { hit in
            SearchResultRow(hit: hit, coverage: results.coverage[hit.room].map(CoverageLabel.init) ?? .complete, source: results.source(of: hit))
        }
    }

    /// The state line of a state.
    private static func status(of state: SearchState) -> String? {
        switch state {
        case .idle: nil
        case .searching: L10n.searchSearching()
        case .results(let results) where results.server == .searching: L10n.searchSearching()
        case .results(let results) where Self.serverFailed(results.server): L10n.searchServerFailed()
        case .results(let results) where results.hits.isEmpty: L10n.searchNoResults()
        case .results: nil
        case .failed: L10n.searchFailed()
        }
    }

    /// Whether the server search's last page failed.
    private static func serverFailed(_ progress: ServerSearchProgress) -> Bool {
        if case .failed = progress { true } else { false }
    }

    /// How the server button shows for a state.
    private static func serverOffer(of state: SearchState) -> ServerSearchOffer {
        guard case .results(let results) = state else {
            return .hidden
        }
        switch results.server {
        case .notOffered, .finished: return .hidden
        case .offered, .more, .failed: return .enabled
        case .searching: return .disabled
        }
    }

    /// Shows or hides the server button.
    private func showServerOffer(_ offer: ServerSearchOffer) {
        guard offer != serverOffer else {
            return
        }
        serverOffer = offer
        serverButton.isHidden = offer == .hidden
        serverButton.isEnabled = offer == .enabled
        view.needsLayout = true
    }

    /// Shows the state line.
    private func showStatus(_ text: String?) {
        guard text != statusText else {
            return
        }
        statusText = text
        status.show(text.map { [RowLine(text: $0, frame: NSRect(x: 12, y: 3, width: max(view.bounds.width - 24, 0), height: 16), style: .secondary)] } ?? [])
        status.setAccessibilityElement(text != nil)
        status.setAccessibilityRole(.staticText)
        status.setAccessibilityLabel(text)
        view.needsLayout = true
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }
}

/// The table's data and row views.
extension SearchResultsViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The results shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count
    }

    /// A result row: the message text and its room's coverage.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let view = tableView.makeView(withIdentifier: SearchResultRowView.reuseIdentifier, owner: nil) as? SearchResultRowView ?? SearchResultRowView()
        view.show(displayed[row])
        return view
    }

    /// Rows have no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// Choosing a result opens its event.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard displayed.indices.contains(row) else {
            return
        }
        let hit = displayed[row].hit
        open(.event(account, hit.room, hit.event, .main))
    }
}

/// One search result as the table shows it.
nonisolated package struct SearchResultRow: Equatable {
    /// The hit.
    package let hit: SearchHit
    /// Its room's coverage.
    package let coverage: CoverageLabel
    /// Where it was found (SEARCH-08).
    package let source: SearchResultSource

    /// The secondary line: the source label of a result only the server returned, then the room's coverage.
    package var detail: String {
        let label = source == .server ? L10n.searchFromServer() : ""
        return [label, coverage.text].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// How the button that searches the server shows.
nonisolated package enum ServerSearchOffer: Sendable, Equatable {
    /// Nothing to search on the server.
    case hidden
    /// Shown and available.
    case enabled
    /// Shown while a page is on its way.
    case disabled
}

/// What a result's coverage label says (backbone 5.5 "Search coverage").
nonisolated package enum CoverageLabel: Sendable, Equatable {
    /// The room's history is complete and fully indexed.
    case complete
    /// Older history is not stored here.
    case partialHistory
    /// Some messages wait for keys or indexing.
    case stillIndexing

    /// The label of a room's coverage.
    package init(_ coverage: SearchCoverage) {
        switch coverage.history {
        case .gapsRemain:
            self = .partialHistory
        case .reachesRoomStart, .reachesVisibilityLimit:
            self = coverage.waitingForKeys > 0 || coverage.indexing > 0 ? .stillIndexing : .complete
        }
    }

    /// The label's text; empty when complete.
    package var text: String {
        switch self {
        case .complete: ""
        case .partialHistory: L10n.searchPartialHistory()
        case .stillIndexing: L10n.searchStillIndexing()
        }
    }
}

/// One result row: the text with its source and coverage labels, read together by VoiceOver.
final class SearchResultRowView: NSTableRowView {
    /// The reuse identifier.
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("search.row")

    /// The texts.
    private let texts = RowTextView()
    /// The result shown.
    private var result: SearchResultRow?

    /// An empty row.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        addSubview(texts)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Texts are framed from the top.
    override var isFlipped: Bool {
        true
    }

    /// Shows `result`.
    func show(_ result: SearchResultRow) {
        self.result = result
        needsLayout = true
    }

    /// Frames the texts.
    override func layout() {
        super.layout()
        guard let result else {
            return
        }
        texts.frame = bounds
        texts.show([
            RowLine(text: result.hit.text.revealForDisplay(), frame: NSRect(x: 12, y: 5, width: max(bounds.width - 24, 0), height: 18), style: .summary),
            RowLine(text: result.detail, frame: NSRect(x: 12, y: 24, width: max(bounds.width - 24, 0), height: 16), style: .secondary),
        ])
    }

    /// The text, the source and the coverage.
    override func accessibilityLabel() -> String? {
        guard let result else {
            return nil
        }
        let text = result.hit.text.revealForDisplay()
        return result.detail.isEmpty ? text : "\(text), \(result.detail)"
    }
}
