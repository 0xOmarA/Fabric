package import AppKit
internal import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricSearch
internal import FabricMedia
internal import FabricStore
internal import FabricStrings
package import Foundation

/// The results card (DESIGN.md 3.6.3 to 3.6.6, [C64]): the header with 'Results for “glass”' and the scope control, the
/// tab row (All, Messages, Conversations, Files, each with its count), and the list: the coverage note, the
/// conversations, the files, the message cards newest first, then the server search row and its footnote.
///
/// Only the newest query's results reach the list: `SearchModel` discards answers for older sequence numbers, and the
/// controller re-reads the model at each frame. Each change of the shown hits asks the describer for the cards' context,
/// sender and time off the main actor; while the first answer of a query is on its way the list shows loading cards.
/// Choosing a result opens it beside the card through `open`; the server row asks the model for the next server page.
///
/// ```swift
/// let results = SearchResultsViewController(account: key, scheduler: scheduler, describer: describer) { navigate($0) }
/// results.show(searchModel)
/// results.search("glass", scope: .everywhere)
/// ```
package final class SearchResultsViewController: NSViewController, FrameClient {
    /// The header's height: the 44 pt title row and the 34 pt tab row, its foot level with the conversation card's.
    package static let headerHeight: CGFloat = 78

    /// The account searched.
    private let account: AccountKey
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// Where the cards' context, senders and times and the matching conversations come from.
    private let describer: (any SearchResultsDescribing)?
    /// Where an opened result goes.
    private let open: (Destination) -> Void
    /// Whether and how the account searches its server.
    package var server = SearchServerReach.guest
    /// Whether the account is online.
    package var online: () -> Bool = { true }
    /// The wall clock the cards' times are relative to.
    package var now: () -> Date = { Date() }
    /// Called when the scope control chooses a scope.
    package var scopeChanged: (SearchScopeChoice) -> Void = { _ in }
    /// Called when a space result is chosen (3.6.5: search closes and the space's rail tile is chosen).
    package var spaceChosen: (RoomId) -> Void = { _ in }
    /// Return or a double-click on a result: it becomes the window's conversation and search closes.
    package var committed: (Destination) -> Void = { _ in }
    /// Escape in the list.
    package var escaped: () -> Void = {}
    /// Where photos' and videos' thumbnails come from.
    package var files: (any MediaFiles)?
    /// The automatic download limit an image without a sender thumbnail is fetched under.
    package var downloadLimit = AutomaticDownloadLimit.standardBytes
    /// The decoded thumbnails, by event.
    private var pictures: [EventId: CGImage] = [:]
    /// The thumbnails asked for.
    private var picturesAsked: Set<EventId> = []
    /// The header.
    package let header = SearchResultsHeaderView()
    /// The scroll view of the list.
    private let scrollView = NSScrollView()
    /// The list.
    package let table = NSTableView()
    /// The server row, kept so its state and its button survive reloads.
    package let serverRow: SearchServerRowView
    /// The search shown.
    package private(set) var model: SearchModel?
    /// The query as typed.
    package private(set) var query = ""
    /// Where the query looks.
    package private(set) var scope = SearchScopeChoice.everywhere
    /// The conversation the scope control offers, with its name, when one was open or the search was scoped.
    package private(set) var scopeConversation: (room: RoomId, name: String)?
    /// The tab shown.
    package private(set) var selectedTab = SearchTab.all
    /// The rows the list shows.
    package private(set) var items: [SearchListItem] = []
    /// What the list is built from, once a query ran.
    package private(set) var content: SearchResultsContent?
    /// The hits shown, one row per hit with its source, newest message first.
    package private(set) var displayed: [SearchResultRow] = []
    /// The state line's text: searching, no results or a failure; nil while results show.
    package private(set) var statusText: String?
    /// How the server row offers a server search.
    package private(set) var serverOffer = ServerSearchOffer.hidden
    /// The chosen result's event.
    package private(set) var chosen: EventId?
    /// The listing of the newest described hits.
    private var listing: (key: DescribedHits, value: SearchListing)?
    /// The hits a describe task is reading.
    private var describing: DescribedHits?
    /// The matching conversations of the query, once read.
    private var conversations: (query: String, value: [SearchConversation])?
    /// The off-main reads.
    private let tasks: ModelTasks
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// Results of `account`'s searches, applied at `scheduler`'s frames, described by `describer` and opened through
    /// `open`.
    package init(
        account: AccountKey, scheduler: any FrameScheduling, describer: (any SearchResultsDescribing)? = nil, census: ResourceCensus = .standalone(),
        open: @escaping (Destination) -> Void
    ) {
        tasks = ModelTasks(census: census)
        self.account = account
        self.scheduler = scheduler
        self.describer = describer
        self.open = open
        serverRow = SearchServerRowView(target: nil, action: nil)
        super.init(nibName: nil, bundle: nil)
        serverRow.button.target = self
        serverRow.button.action = #selector(searchServer(_:))
        serverRow.retry.target = self
        serverRow.retry.action = #selector(searchServer(_:))
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The server row's button.
    package var serverButton: NSButton {
        serverRow.button
    }

    /// Builds the header and the list.
    package override func loadView() {
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 532, height: 800))
        container.identifier = SearchIdentifier.resultsCard
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("search.results"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L10n.searchResultsLabel())
        table.target = self
        table.doubleAction = #selector(openChosen(_:))
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        header.tabChosen = { [weak self] tab in
            self?.choose(tab: tab)
        }
        header.scopeChosen = { [weak self] index in
            self?.chooseScope(index)
        }
        container.addSubview(scrollView)
        container.addSubview(header)
        view = container
    }

    /// Frames the header and the list.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        scrollView.frame = CGRect(x: 0, y: Self.headerHeight, width: bounds.width, height: max(bounds.height - Self.headerHeight, 0))
        table.tableColumns.first?.width = scrollView.contentSize.width
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
    }

    /// Shows `model`'s results.
    package func show(_ model: SearchModel) {
        self.model = model
        requestFrame()
    }

    /// Offers `conversation` as the scope control's second segment (the conversation open when search started).
    package func offerScope(_ conversation: (room: RoomId, name: String)?) {
        scopeConversation = conversation
        header.showScope(conversation: conversation?.name, scoped: scope != .everywhere)
    }

    /// Searches `text` in `scope`: the model's query, and the conversations matching it when the scope is everywhere.
    package func search(_ text: String, scope: SearchScopeChoice) {
        query = text
        self.scope = scope
        chosen = nil
        model?.query(text, scope: scope.scope)
        header.show(title: SearchWords.title(query: text))
        header.showScope(conversation: scopeConversation?.name, scoped: scope != .everywhere)
        if case .everywhere = scope, let describer, !text.isEmpty {
            tasks.spawn { [weak self] in
                let matches = await describer.conversations(matching: text)
                self?.conversationsRead(matches, for: text)
            }
        } else {
            conversations = (text, [])
        }
        requestFrame()
    }

    /// Shows `tab`.
    package func choose(tab: SearchTab) {
        guard tab != selectedTab else {
            return
        }
        selectedTab = tab
        header.select(tab)
        apply()
    }

    /// Chooses the result of `event` and opens it beside the card; a hit whose card is still being described opens at
    /// once and is marked chosen when its card shows.
    package func choose(_ event: EventId) {
        if let row = items.firstIndex(where: { if case .message(let card) = $0 { card.hit.event == event } else { false } }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if let hit = displayed.first(where: { $0.hit.event == event })?.hit {
            chosen = event
            open(.event(account, hit.room, hit.event, .main))
        }
    }

    /// Asks for the next server page.
    package func pressServerRow() {
        model?.searchServer()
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
        displayed = Self.rows(of: state)
        statusText = Self.status(of: state)
        serverOffer = Self.serverOffer(of: state)
        if case .results(let results) = state {
            describe(results)
        }
        apply(state)
    }

    /// Builds the content of `state` and shows the selected tab's rows.
    private func apply(_ state: SearchState? = nil) {
        guard let state = state ?? model?.state else {
            return
        }
        let phase: SearchPhase?
        switch state {
        case .idle:
            phase = nil
        case .searching:
            phase = .loading
        case .failed:
            phase = .failed
        case .results(let results):
            if let listing, listing.key.sequence == results.query.sequence {
                phase = .listed(listing.value.cards, results.server)
            } else if describer == nil {
                phase = .listed(Self.plainCards(of: results, query: query), results.server)
            } else {
                phase = .loading
            }
        }
        guard let phase else {
            content = nil
            show([])
            return
        }
        let matches = conversations?.query == query ? conversations?.value ?? [] : []
        let indexing: Int =
            if case .results(let results) = state {
                results.coverage.values.filter { $0.indexing > 0 || $0.waitingForKeys > 0 }.count
            } else { 0 }
        let input = SearchResultsInput(
            query: query, phase: phase, conversations: matches, files: listing?.value.files ?? [],
            encryptedInScope: listing?.value.encryptedInScope ?? false, indexing: indexing, online: online(), server: server)
        let content = SearchResultsContent(input)
        self.content = content
        header.show(counts: content.counts)
        if let row = content.server.row {
            serverRow.show(row)
        } else {
            serverRow.hide()
        }
        show(content.items(for: selectedTab))
    }

    /// Shows `rows`, reloading the list when they changed.
    private func show(_ rows: [SearchListItem]) {
        guard rows != items else {
            return
        }
        items = rows
        table.reloadData()
        if let chosen, let row = items.firstIndex(where: { if case .message(let card) = $0 { card.hit.event == chosen } else { false } }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    /// Reads the cards of `results` unless they are read or being read.
    private func describe(_ results: SearchResults) {
        guard let describer else {
            return
        }
        let key = DescribedHits(sequence: results.query.sequence, events: results.hits.map(\.event), sources: results.sources)
        guard key != listing?.key, key != describing else {
            return
        }
        describing = key
        let hits = results.hits
        let sources = results.sources
        let query = query
        let scope = scope
        let now = now()
        tasks.spawn { [weak self] in
            let listing = await describer.listing(of: hits, sources: sources, query: query, scope: scope, now: now)
            self?.described(listing, for: key)
        }
    }

    /// Takes a listing: applied when it is still the newest query's.
    private func described(_ value: SearchListing, for key: DescribedHits) {
        if describing == key {
            describing = nil
        }
        guard key.sequence == model?.sequence else {
            return
        }
        listing = (key, value)
        requestFrame()
    }

    /// Takes the conversations matching `text`.
    private func conversationsRead(_ matches: [SearchConversation], for text: String) {
        guard text == query else {
            return
        }
        conversations = (text, matches)
        requestFrame()
    }

    /// Cards of `results` without a describer: each hit in its room, named by the room's ID.
    private static func plainCards(of results: SearchResults, query: String) -> [SearchMessageCard] {
        results.hits.map { hit in
            SearchMessageCard(
                hit: hit, context: .room(name: hit.room.rawValue, mark: .publicRoom), sender: SearchSender(user: nil, name: ""), time: "",
                onServer: results.source(of: hit) == .server, marks: SearchMessageCard.marks(of: hit, query: query))
        }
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

    /// How the server row offers a search for a state.
    private static func serverOffer(of state: SearchState) -> ServerSearchOffer {
        guard case .results(let results) = state else {
            return .hidden
        }
        switch results.server {
        case .notOffered, .finished, .unsupported: return .hidden
        case .offered, .more, .failed: return .enabled
        case .searching: return .disabled
        }
    }

    /// The server row's action.
    @objc private func searchServer(_ sender: NSButton) {
        pressServerRow()
    }

    /// The scope control chose segment `index`.
    private func chooseScope(_ index: Int) {
        let choice: SearchScopeChoice = index == 1 ? scopeConversation.map { .conversation($0.room) } ?? .everywhere : .everywhere
        guard choice != scope else {
            return
        }
        scopeChanged(choice)
        search(query, scope: choice)
    }

    /// A double-click or Return makes the chosen result the window's conversation at that event.
    @objc private func openChosen(_ sender: Any?) {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard items.indices.contains(row) else {
            return
        }
        switch items[row] {
        case .message(let card): committed(.event(account, card.hit.room, card.hit.event, .main))
        case .document(let file): committed(.event(account, file.room, file.event, .main))
        case .conversation(let conversation): committed(.room(account, .room(conversation.room), via: []))
        default: break
        }
    }

    /// Return in the list commits the chosen result.
    override package func insertNewline(_ sender: Any?) {
        openChosen(sender)
    }

    /// Escape in the list closes search.
    override package func cancelOperation(_ sender: Any?) {
        escaped()
    }

    /// Opens `item` beside the card.
    private func open(item: SearchListItem) {
        switch item {
        case .message(let card):
            chosen = card.hit.event
            open(.event(account, card.hit.room, card.hit.event, .main))
        case .document(let file):
            chosen = file.event
            open(.event(account, file.room, file.event, .main))
        case .conversation(let conversation):
            if conversation.mark == .space {
                spaceChosen(conversation.room)
            } else {
                open(.room(account, .room(conversation.room), via: []))
            }
        default:
            break
        }
    }

    /// "Show All n" chose its group's tab.
    @objc private func showAll(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard items.indices.contains(row), case .groupHeader(let tab, _) = items[row] else {
            return
        }
        choose(tab: tab)
    }

    /// Asks the media repository for `file`'s thumbnail once; a decoded one shows in the rows drawing it.
    private func askForPicture(_ file: SearchFileResult) {
        guard let files, let media = file.media, !picturesAsked.contains(file.event), let pixels = try? TargetPixels(192),
            case .request(let request) = GalleryMediaRequests.thumbnail(of: GalleryEntry(media), pixels: pixels, automaticLimit: downloadLimit)
        else {
            return
        }
        picturesAsked.insert(file.event)
        let event = file.event
        tasks.spawn { [weak self] in
            let subscription = await files.subscribe(request, for: MediaConsumer())
            for await state in subscription.states {
                if case .ready(.still(let decoded)) = state {
                    self?.pictureDecoded(decoded.image, for: event)
                    break
                }
                if case .failed = state {
                    break
                }
            }
            await files.release(subscription)
        }
    }

    /// Shows a decoded thumbnail in the rows drawing it.
    private func pictureDecoded(_ picture: CGImage, for event: EventId) {
        pictures[event] = picture
        table.enumerateAvailableRowViews { view, _ in
            (view as? SearchVisualsRowView)?.show(picture, for: event)
        }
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

/// The list's data and row views.
extension SearchResultsViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The rows shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    /// Each row's height at the list's width.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row) else {
            return 1
        }
        return SearchRowMetrics.height(of: items[row], width: max(tableView.bounds.width, 1))
    }

    /// The row view of an item; loading the last rows asks for the next local page.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard items.indices.contains(row) else {
            return nil
        }
        if row >= items.count - 4 {
            model?.loadMore()
        }
        switch items[row] {
        case .coverageNote(let note):
            return SearchNoteRowView(note: note)
        case .groupHeader(let tab, let count):
            return SearchGroupHeaderView(tab: tab, showAll: count, target: self, action: #selector(showAll(_:)))
        case .conversation(let conversation):
            return SearchConversationRowView(conversation: conversation, query: query)
        case .visuals(let files):
            files.forEach(askForPicture)
            return SearchVisualsRowView(files: files, pictures: pictures)
        case .document(let file):
            return SearchDocumentRowView(file: file, query: query)
        case .message(let card):
            let view = SearchMessageCardView(card: card)
            view.chosen = card.hit.event == chosen
            return view
        case .skeleton:
            return SearchSkeletonRowView()
        case .empty(let tab):
            return SearchEmptyRowView(tab: tab)
        case .unavailable:
            return SearchUnavailableRowView(target: self, action: #selector(retryQuery(_:)))
        case .serverRow(let state):
            serverRow.show(state)
            return serverRow
        case .serverFootnote(let footnote):
            return SearchFootnoteRowView(footnote: footnote)
        }
    }

    /// Rows have no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// Messages, conversations and documents can be chosen.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard items.indices.contains(row) else {
            return false
        }
        switch items[row] {
        case .message, .conversation, .document: return true
        default: return false
        }
    }

    /// Choosing a result opens it beside the card and marks it chosen.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard items.indices.contains(row) else {
            return
        }
        let item = items[row]
        if case .message(let card) = item, card.hit.event == chosen {
            markChosen()
            return
        }
        open(item: item)
        markChosen()
    }

    /// Marks the chosen card and row.
    private func markChosen() {
        table.enumerateAvailableRowViews { view, _ in
            if let card = view as? SearchMessageCardView {
                card.chosen = card.card.hit.event == chosen
            }
        }
    }

    /// Try Again of the unavailable state runs the query again.
    @objc private func retryQuery(_ sender: NSButton) {
        search(query, scope: scope)
    }
}

/// The hits a listing describes.
nonisolated struct DescribedHits: Equatable {
    /// The query's sequence.
    let sequence: UInt64
    /// The events, in order.
    let events: [EventId]
    /// Where each was found.
    let sources: [EventId: SearchResultSource]
}

/// One search result as the list's tests read it.
nonisolated package struct SearchResultRow: Equatable {
    /// The hit.
    package let hit: SearchHit
    /// Its room's coverage.
    package let coverage: CoverageLabel
    /// Where it was found (SEARCH-08).
    package let source: SearchResultSource

    /// What VoiceOver adds after the card: "on server" for a hit only the server found.
    package var detail: String {
        source == .server ? L10n.searchOnServerSpoken() : ""
    }
}

/// How the server row offers a search.
nonisolated package enum ServerSearchOffer: Sendable, Equatable {
    /// Nothing to search on the server.
    case hidden
    /// Shown and available.
    case enabled
    /// Shown while a page is on its way.
    case disabled
}

/// What a room's coverage says (backbone 5.5 "Search coverage"); the card states it in its coverage note.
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
}

/// The identifiers the search surfaces name their views with, which the design harness reads as regions and parts.
nonisolated package enum SearchIdentifier {
    /// The results card's surface.
    package static let resultsCardSurface = NSUserInterfaceItemIdentifier("fabric.design.card fabric.part.search-results")
    /// The results card's content.
    package static let resultsCard = NSUserInterfaceItemIdentifier("fabric.part.search-results-list")
    /// The results card's header.
    package static let resultsHeader = NSUserInterfaceItemIdentifier("fabric.design.side-card-header fabric.part.search-header")
    /// The suggestions panel's content.
    package static let suggestions = NSUserInterfaceItemIdentifier("fabric.part.search-suggestions")
}
