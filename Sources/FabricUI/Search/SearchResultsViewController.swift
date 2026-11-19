package import AppKit
internal import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricRuntime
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
    /// Where people's photos come from: the account's, the sidebar's source; set by the window.
    package weak var avatars: (any RoomAvatarImages)?
    /// The header's height, where the list starts: the title row and the tab row with the hard edge, level with the
    /// conversation header's, then the scope chips' row under it (Slack's filter row).
    package static let headerHeight: CGFloat = SearchResultsHeaderView.height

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
    /// Whether the account is online, read under observation at each frame: an observable source read here (the room
    /// list's freshness) asks for a frame when it changes, so going offline or back online shows while results show.
    package var online: () -> Bool = { true }
    /// The wall clock the cards' times are relative to.
    package var now: () -> Date = { Date() }
    /// Called when the scope control chooses a scope, with the scoped conversation's name (nil for everywhere).
    package var scopeChanged: (SearchScopeChoice, SearchScopeName?) -> Void = { _, _ in }
    /// Called when a space result is chosen (3.6.5: search closes and the space's rail tile is chosen).
    package var spaceChosen: (RoomId) -> Void = { _ in }
    /// Return or a double-click on a result: it becomes the window's conversation and search closes.
    package var committed: (Destination) -> Void = { _ in }
    /// Escape in the list.
    package var escaped: () -> Void = {}
    /// Space or a double-click on a file: Quick Look over the tab's files (their media, in the list's order) from the
    /// one at the index (3.6.5).
    package var quickLook: ([MediaItem], Int) -> Void = { _, _ in }
    /// Opens a photo or a video result in the window's media viewer (DESIGN.md C71); false for any other file, which
    /// keeps Quick Look.
    package var openViewer: (MediaItem, RoomId) -> Bool = { _, _ in false }
    /// Where photos' and videos' thumbnails come from.
    package var files: (any MediaFiles)?
    /// The automatic download limit an image without a sender thumbnail is fetched under.
    package var downloadLimit = AutomaticDownloadLimit.standardBytes
    /// The decoded thumbnails, by event.
    private var pictures: [EventId: CGImage] = [:]
    /// The thumbnails asked for.
    private var picturesAsked: Set<EventId> = []
    /// Where the result count is announced (DESIGN.md 3.32.6): once typing has stopped for `countPause`, at medium
    /// priority and only while VoiceOver runs, again whenever the count listed changes (another scope with the same
    /// words, server results that arrive later); nothing is announced until the window gives one.
    package var poster: (any AccessibilityPosting)?
    /// Whether VoiceOver runs; no count is announced without one.
    package var screenReader: (any ScreenReaderStatus)?
    /// The clock the pause after typing is measured on; no count is announced without one.
    package var clock: (any InstantClock)?
    /// How long typing must have stopped before a count is announced.
    package static let countPause: Duration = .seconds(1)
    /// When the query or its scope last changed: a key typed, a scope chosen.
    private var typedAt: ContinuousClock.Instant?
    /// The count the list shows now, nil while none is listed.
    private var listedCount: SpokenCount?
    /// The count last announced, until the results are cleared.
    private var announcedCount: SpokenCount?
    /// The timer that announces the listed count once typing has paused, while one waits.
    private var countTimer: ModelTask?
    /// The count timer's task, apart from the list's work so a test waits for it alone.
    private let countTasks = ModelTasks()
    /// The header.
    package let header = SearchResultsHeaderView()
    /// The scroll view of the list.
    private let scrollView = NSScrollView()
    /// The list.
    package let table: NSTableView = SearchResultsTableView()
    /// The server row, kept so its state and its button survive reloads.
    package let serverRow: SearchServerRowView
    /// The search shown.
    package private(set) var model: SearchModel?
    /// The query as typed.
    package private(set) var query = ""
    /// Where the query looks.
    package private(set) var scope = SearchScopeChoice.everywhere
    /// The conversation the scope control offers, with its name, when one was open or the search was scoped.
    package private(set) var scopeConversation: (room: RoomId, name: SearchScopeName)?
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
    /// The tile a row of tiles chooses when it is selected: the one clicked, else its first.
    private var chosenTile: EventId?
    /// Whether the chosen result shows beside the results; false once the results replaced it again (Back below
    /// 980 pt), so choosing it again opens it again.
    package private(set) var chosenShown = false
    /// The timeline the chosen event was opened in: a result opened before its card was described opens in the main
    /// timeline, and opens again in its thread once the card says it is a thread reply.
    private var chosenThread: ThreadSelection = .main
    /// Whether the account was online at the last frame.
    package private(set) var isOnline = true
    /// Whether the list selects the chosen result's row again after a reload, which marks it rather than opening it.
    private var reselecting = false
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
    /// The list's hover (the shared tracker, C34's rule for a list): the result under the pointer, a message card, a
    /// conversation or document row, or a photo or video tile. Hover is a look and the pointing hand only: it never
    /// chooses a result, so it opens nothing and sends nothing (a result only looked at sends no receipt).
    package let hover: HoverTracker<SearchHoverTarget>
    /// The pointer's shape over the list: the pointing hand over a result.
    package let pointerCursor = PointerCursor()
    /// Follows the list's scrolling, which moves results under a resting pointer.
    private var scrollObservation: NotificationObservation?

    /// Results of `account`'s searches, applied at `scheduler`'s frames, described by `describer` and opened through
    /// `open`; the hover's trace counts its lines on `clock`.
    package init(
        account: AccountKey, scheduler: any FrameScheduling, describer: (any SearchResultsDescribing)? = nil, census: ResourceCensus = .standalone(),
        clock: any InstantClock = TimeSourceInstantClock(.system), open: @escaping (Destination) -> Void
    ) {
        hover = HoverTracker(container: .searchResults, clock: clock)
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
        hover.element = { [weak self] point in self?.hoverTarget(at: point) }
        hover.elementKind = { target in
            switch target {
            case .none: .none
            case .tile: .fileItem
            case .some: .row
            }
        }
        hover.changed = { [weak self] _, _ in self?.showHover() }
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The server row's button.
    package var serverButton: SearchOutlinedButton {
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
        // The list's identifier reaches Accessibility on the list itself: the container is no element, so an identifier
        // set only on it is never seen outside the app.
        table.setAccessibilityIdentifier(SearchIdentifier.resultsCard.rawValue)
        table.target = self
        table.action = #selector(clicked(_:))
        table.doubleAction = #selector(doubleClicked(_:))
        (table as? SearchResultsTableView)?.spacePressed = { [weak self] in
            self?.quickLookChosenFile() ?? false
        }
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
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.hover.recompute(.scroll)
        }
    }

    /// Frames the header and the list.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        scrollView.frame = CGRect(x: 0, y: Self.headerHeight, width: bounds.width, height: max(bounds.height - Self.headerHeight, 0))
        table.tableColumns.first?.width = scrollView.contentSize.width
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
        hover.install(on: scrollView)
        rowsMovedUnderThePointer()
    }

    /// The result a click at `point` (window coordinates) would reach: the list's row there when the window's hit test
    /// lands in the list (nothing over it takes the click), a tile of a row of tiles where one is; nil elsewhere, and on
    /// a row that is no result.
    private func hoverTarget(at point: CGPoint) -> SearchHoverTarget? {
        switch table.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: scrollView) else {
                return nil
            }
        case .nothing:
            return nil
        case .outsideWindow:
            break
        }
        let row = table.row(at: table.convert(point, from: nil))
        guard items.indices.contains(row) else {
            return nil
        }
        switch items[row] {
        case .message(let card): return .message(card.hit.event)
        case .conversation(let conversation): return .conversation(conversation.room)
        case .document(let file): return .document(file.event)
        case .visuals:
            guard let tiles = table.rowView(atRow: row, makeIfNecessary: false) as? SearchVisualsRowView,
                let index = tiles.tileIndex(at: tiles.convert(point, from: nil))
            else {
                return nil
            }
            return .tile(tiles.files[index].event)
        default: return nil
        }
    }

    /// Shows the hover look on the loaded result the hover is on and on no other, and the pointing hand while one is.
    private func showHover() {
        if hover.current == nil {
            pointerCursor.leave()
        } else {
            pointerCursor.follow(.pointingHand)
        }
        table.enumerateAvailableRowViews { view, _ in
            (view as? SearchRowView)?.showHover(of: hover.current)
        }
    }

    /// The results were laid out again or reloaded under a pointer that may not have moved: the hover is decided again,
    /// and every loaded row shows it or not.
    private func rowsMovedUnderThePointer() {
        hover.recompute(.layout)
        showHover()
    }

    /// Shows `model`'s results.
    package func show(_ model: SearchModel) {
        self.model = model
        requestFrame()
    }

    /// Offers `conversation` as the scope control's second segment (the conversation open when search started).
    package func offerScope(_ conversation: (room: RoomId, name: SearchScopeName)?) {
        scopeConversation = conversation
        header.showScope(conversation: conversation?.name, scoped: scope != .everywhere)
    }

    /// Searches `text` in `scope`: the model's query, and the conversations matching it when the scope is everywhere.
    /// The list's selection goes with the old results, so the result at the same place in the new list can be chosen.
    package func search(_ text: String, scope: SearchScopeChoice) {
        query = text
        self.scope = scope
        clearChoice()
        restartCountPause()
        model?.query(text, scope: scope.scope)
        header.show(title: SearchWords.title(query: text), query: text)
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
    /// once and is marked chosen when its card shows. A result already chosen opens again when the results replaced it.
    package func choose(_ event: EventId) {
        if let row = items.firstIndex(where: { Self.event(of: $0) == event }) {
            choose(row: row)
        } else if let hit = displayed.first(where: { $0.hit.event == event })?.hit {
            chosen = event
            chosenThread = .main
            chosenShown = true
            open(.event(account, hit.room, hit.event, .main))
        }
    }

    /// The results show again in place of the chosen result's conversation (Back below 980 pt): choosing it again opens
    /// it again.
    package func resultsReturned() {
        chosenShown = false
    }

    /// Opens the chosen result beside the results again (Forward to results Back left).
    package func reopenChosen() {
        let row = table.selectedRow
        guard items.indices.contains(row) else {
            return
        }
        open(item: items[row])
        markChosen()
    }

    /// The words the result of `event` marks: the server's highlights for a hit the server found, else the query's terms.
    package func marks(of event: EventId) -> [String] {
        if let card = content?.cards.first(where: { $0.hit.event == event }) {
            return card.marks
        }
        if let hit = displayed.first(where: { $0.hit.event == event })?.hit {
            return SearchMessageCard.marks(of: hit, query: query)
        }
        return query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The list's scroll position, which results shown again by Back or Forward take back.
    package var scrollOffset: CGPoint {
        get { scrollView.contentView.bounds.origin }
        set {
            let clip = scrollView.contentView
            let maximum = max(table.bounds.height - clip.bounds.height, 0)
            clip.scroll(to: CGPoint(x: 0, y: min(max(newValue.y, 0), maximum)))
            scrollView.reflectScrolledClipView(clip)
        }
    }

    /// Chooses the result in `row`: a row not selected is selected, which opens it; the selected row opens again unless
    /// it shows beside the results.
    private func choose(row: Int) {
        guard items.indices.contains(row), tableView(table, shouldSelectRow: row) else {
            return
        }
        guard table.selectedRow == row else {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            return
        }
        if !chosenShown {
            open(item: items[row])
            markChosen()
        }
    }

    /// A click on a row: one that changed the selection opened it already; a click on the selected row opens it again
    /// when the results replaced it.
    @objc private func clicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, row == table.selectedRow else {
            return
        }
        choose(row: row)
    }

    /// Forgets the chosen result and the list's selection.
    private func clearChoice() {
        chosen = nil
        chosenTile = nil
        chosenShown = false
        chosenThread = .main
        if table.selectedRow >= 0 {
            table.deselectAll(nil)
        }
    }

    /// The event of a message card or a document row.
    private static func event(of item: SearchListItem) -> EventId? {
        switch item {
        case .message(let card): card.hit.event
        case .document(let file): file.event
        default: nil
        }
    }

    /// The files of the tab shown, in the list's order: the photos and videos of its rows of tiles and its documents.
    package var tabFiles: [SearchFileResult] {
        items.flatMap { item -> [SearchFileResult] in
            switch item {
            case .visuals(let files): files
            case .document(let file): [file]
            default: []
            }
        }
    }

    /// The file chosen in the list: a document row's, or the chosen tile of a row of tiles.
    package var chosenFile: SearchFileResult? {
        let row = table.selectedRow
        guard items.indices.contains(row) else {
            return nil
        }
        switch items[row] {
        case .document(let file): return file
        case .visuals(let files): return files.first { $0.event == chosen } ?? files.first
        default: return nil
        }
    }

    /// Space: Quick Look over the tab's files from the chosen one; false when no file is chosen.
    private func quickLookChosenFile() -> Bool {
        guard let file = chosenFile else {
            return false
        }
        quickLook(over: file)
        return true
    }

    /// A photo or a video in the media viewer; Quick Look over the tab's other files that can be opened, from `file`.
    private func quickLook(over file: SearchFileResult) {
        if let media = file.media, openViewer(media, file.room) {
            return
        }
        let openable = tabFiles.filter { $0.media.map { MediaViewerKind($0.kind) == nil } ?? false }
        guard let index = openable.firstIndex(where: { $0.event == file.event }) else {
            return
        }
        quickLook(openable.compactMap(\.media), index)
    }

    /// A click on a tile of the row of tiles `view`: it chooses that file and opens its message beside the results; a
    /// double-click opens Quick Look over the tab's files from it.
    private func tileClicked(_ view: SearchVisualsRowView, index: Int, clicks: Int) {
        let row = table.row(for: view)
        guard items.indices.contains(row), case .visuals(let files) = items[row], files.indices.contains(index) else {
            return
        }
        let file = files[index]
        if table.selectedRow != row {
            chosenTile = file.event
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if chosen != file.event || !chosenShown {
            choose(file: file)
        }
        if clicks >= 2 {
            quickLook(over: file)
        }
    }

    /// Chooses `file` and opens its message beside the results, as a message result (3.6.5).
    private func choose(file: SearchFileResult) {
        chosen = file.event
        chosenTile = file.event
        chosenThread = file.thread
        chosenShown = true
        open(.event(account, file.room, file.event, file.thread))
        markChosen()
    }

    /// ← and → in a row of tiles choose the tile before or after.
    override package func moveLeft(_ sender: Any?) {
        stepTile(by: -1)
    }

    /// ← and → in a row of tiles choose the tile before or after.
    override package func moveRight(_ sender: Any?) {
        stepTile(by: 1)
    }

    /// Chooses the tile `offset` away from the chosen one in the selected row of tiles.
    private func stepTile(by offset: Int) {
        let row = table.selectedRow
        guard items.indices.contains(row), case .visuals(let files) = items[row] else {
            return
        }
        let current = files.firstIndex { $0.event == chosen } ?? 0
        let next = current + offset
        guard files.indices.contains(next) else {
            return
        }
        choose(file: files[next])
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
        let online = online
        let (state, isOnline) = withObservationTracking {
            (model.state, online())
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        self.isOnline = isOnline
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
            if let listing = current(listing) {
                phase = .listed(listing.cards, results.server)
            } else if describer == nil {
                phase = .listed(Self.plainCards(of: results, query: query), results.server)
            } else {
                phase = .loading
            }
        }
        guard let phase else {
            content = nil
            listedCount = nil
            announcedCount = nil
            show([])
            return
        }
        let matches = conversations?.query == query ? conversations?.value ?? [] : []
        let indexing: Int =
            if case .results(let results) = state {
                results.coverage.values.filter { $0.indexing > 0 || $0.waitingForKeys > 0 }.count
            } else { 0 }
        // The files and the scope's encryption come from the newest query's listing only: while a new query loads, or
        // when the local index failed, the previous query's files and note are not shown.
        let described = current(listing)
        let input = SearchResultsInput(
            query: query, phase: phase, conversations: matches, files: described?.files ?? [], encryptedInScope: described?.encryptedInScope ?? false,
            indexing: indexing, online: isOnline, server: server)
        let content = SearchResultsContent(input)
        self.content = content
        header.show(counts: content.counts)
        if case .listed = phase {
            listedCount = SpokenCount(query: query, scope: scope, count: content.counts[.all] ?? 0)
        } else {
            listedCount = nil
        }
        announceCountIfDue()
        if let row = content.server.row {
            serverRow.show(row)
        } else {
            serverRow.hide()
        }
        show(content.items(for: selectedTab))
    }

    /// The query or its scope changed: the count waits for typing to pause again, `countPause` from now.
    private func restartCountPause() {
        guard let clock else {
            return
        }
        let now = clock.now()
        let due = now + Self.countPause
        typedAt = now
        countTimer?.cancel()
        countTimer = countTasks.spawnCancellable { [weak self] in
            do {
                try await clock.sleep(until: due)
            } catch {
                return
            }
            self?.countPauseEnded()
        }
    }

    /// Typing paused for `countPause`: the count listed now is announced.
    private func countPauseEnded() {
        countTimer = nil
        announceCountIfDue()
    }

    /// Announces the count listed now once (DESIGN.md 3.32.6), when typing has paused for `countPause` and VoiceOver
    /// runs: nothing while typing goes on (the pause's timer announces it) or the same count was announced last.
    private func announceCountIfDue() {
        guard let listedCount, listedCount != announcedCount, let clock, let poster else {
            return
        }
        if let typedAt, clock.now() < typedAt + Self.countPause {
            return
        }
        announcedCount = listedCount
        guard case .running = screenReader?.state else {
            return
        }
        poster.announce(SearchWords.count(listedCount.count), priority: .medium, from: table)
    }

    /// Returns once the count's pause timer, if one waits, has ended: a test moves its clock past the pause and awaits
    /// this, then reads what was announced.
    package func countSettled() async {
        _ = await countTasks.settled()
    }

    /// The listing of the newest query, when it is described.
    private func current(_ listing: (key: DescribedHits, value: SearchListing)?) -> SearchListing? {
        guard let listing, case .results(let results) = model?.state, listing.key.sequence == results.query.sequence else {
            return nil
        }
        return listing.value
    }

    /// Shows `rows`, reloading the list when they changed; the chosen result's row stays selected, and no other row
    /// is (the table keeps its selected indexes across a reload, which would leave a stale row selected).
    private func show(_ rows: [SearchListItem]) {
        guard rows != items else {
            return
        }
        items = rows
        table.reloadData()
        defer { rowsMovedUnderThePointer() }
        if let chosen, let row = items.firstIndex(where: { Self.event(of: $0) == chosen }) {
            reselecting = true
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            reselecting = false
            if table.selectedRow == row, case .message(let card) = items[row], card.thread != chosenThread, chosenShown {
                open(item: items[row])
            }
        } else if table.selectedRow >= 0 {
            table.deselectAll(nil)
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

    /// The scope control chose segment `index`: the field names the scope searched, the conversation the control
    /// offers, whichever conversation shows beside the results.
    private func chooseScope(_ index: Int) {
        let choice: SearchScopeChoice = index == 1 ? scopeConversation.map { .conversation($0.room) } ?? .everywhere : .everywhere
        guard choice != scope else {
            return
        }
        scopeChanged(choice, choice == .everywhere ? nil : scopeConversation?.name)
        search(query, scope: choice)
    }

    /// Return makes the chosen result the window's conversation at that event, in its thread for a thread reply: a
    /// message, a conversation, or a file's message.
    private func openChosen(row: Int) {
        guard items.indices.contains(row) else {
            return
        }
        switch items[row] {
        case .message(let card): committed(.event(account, card.hit.room, card.hit.event, card.thread))
        case .document(let file): committed(.event(account, file.room, file.event, file.thread))
        case .visuals(let files):
            if let file = files.first(where: { $0.event == chosen }) ?? files.first {
                committed(.event(account, file.room, file.event, file.thread))
            }
        case .conversation(let conversation): committed(.room(account, .room(conversation.room), via: []))
        default: break
        }
    }

    /// A double-click on the table.
    @objc private func doubleClicked(_ sender: Any?) {
        doubleClick(row: table.clickedRow)
    }

    /// A double-click on `row`: on a message or a conversation it makes that result the window's conversation; on a
    /// file, a document or the row of photos, it opens Quick Look over the tab's files from that file, the photo chosen
    /// in the row (3.6.5: "Space or a double-click opens Quick Look over the tab's files"); a tile's own double-click
    /// reaches the tile.
    package func doubleClick(row: Int) {
        guard items.indices.contains(row) else {
            return
        }
        switch items[row] {
        case .document(let file):
            quickLook(over: file)
        case .visuals(let files):
            if let file = files.first(where: { $0.event == chosenTile }) ?? files.first {
                quickLook(over: file)
            }
        default:
            openChosen(row: row)
        }
    }

    /// Return in the list commits the chosen result; on the server row or the unavailable state's row it presses the
    /// button the row shows (Search Older Messages on the Server, or Try Again), as the arrows reach those rows (3.6.6).
    override package func insertNewline(_ sender: Any?) {
        let row = table.selectedRow
        guard items.indices.contains(row) else {
            return
        }
        switch items[row] {
        case .serverRow: _ = serverRow.pressShown()
        case .unavailable: (table.rowView(atRow: row, makeIfNecessary: false) as? SearchUnavailableRowView)?.retry.performClick(nil)
        default: openChosen(row: row)
        }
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
            chosenThread = card.thread
            chosenShown = true
            open(.event(account, card.hit.room, card.hit.event, card.thread))
        case .document(let file):
            chosen = file.event
            chosenThread = file.thread
            chosenShown = true
            open(.event(account, file.room, file.event, file.thread))
        case .conversation(let conversation):
            if conversation.mark == .space {
                spaceChosen(conversation.room)
            } else {
                chosen = nil
                chosenShown = true
                open(.room(account, .room(conversation.room), via: []))
            }
        case .visuals(let files):
            if let file = files.first(where: { $0.event == chosenTile }) ?? files.first {
                choose(file: file)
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
            following: for await state in subscription.states {
                switch SearchThumbnailStep.after(state) {
                case .show(let image):
                    self?.pictureDecoded(image, for: event)
                    break following
                case .stop:
                    break following
                case .keepFollowing:
                    continue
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
        let view = makeRowView(row)
        if let result = view as? SearchRowView {
            result.showHover(of: hover.current)
            result.keyboardChosen = tableView.selectedRow == row && Self.pressesOnReturn(items[row])
        }
        if Self.isResult(items[row]), let result = view as? SearchRowView, result.readsThroughTarget {
            // VoiceOver's press chooses the result as a click does.
            result.pressTarget.press = { [weak self, weak result] in
                guard let self, let result else {
                    return false
                }
                let current = table.row(for: result)
                guard current >= 0 else {
                    return false
                }
                choose(row: current)
                return true
            }
        }
        return view
    }

    /// The row view of the item at `row`.
    private func makeRowView(_ row: Int) -> NSTableRowView? {
        if row >= items.count - 4 {
            model?.loadMore()
        }
        switch items[row] {
        case .coverageNote(let note):
            return SearchNoteRowView(note: note)
        case .groupHeader(let tab, let count):
            return SearchGroupHeaderView(tab: tab, showAll: count, target: self, action: #selector(showAll(_:)))
        case .conversation(let conversation):
            let view = SearchConversationRowView(conversation: conversation, query: query, avatars: avatars)
            view.chosen = table.selectedRow == row
            return view
        case .visuals(let files):
            files.forEach(askForPicture)
            let view = SearchVisualsRowView(files: files, pictures: pictures, avatars: avatars)
            view.chosen = chosen
            view.tileClicked = { [weak self, weak view] index, clicks in
                guard let self, let view else {
                    return
                }
                self.tileClicked(view, index: index, clicks: clicks)
            }
            return view
        case .document(let file):
            let view = SearchDocumentRowView(file: file, query: query)
            view.chosen = file.event == chosen
            return view
        case .message(let card):
            let view = SearchMessageCardView(card: card, avatars: avatars)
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

    /// Messages, conversations, documents and the photos and videos of a row of tiles can be chosen; the server row
    /// while it offers a button and the unavailable state's row can be selected too, so ↑ and ↓ reach them and Return
    /// presses their button (3.6.6: "the server row is reached by the arrows like any result").
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard items.indices.contains(row) else {
            return false
        }
        return Self.isResult(items[row]) || Self.pressesOnReturn(items[row]) && rowOffersPress(items[row])
    }

    /// Whether `item` is a result, which choosing opens beside the card.
    static func isResult(_ item: SearchListItem) -> Bool {
        switch item {
        case .message, .conversation, .document, .visuals: true
        default: false
        }
    }

    /// Whether `item` is a row whose button Return presses.
    static func pressesOnReturn(_ item: SearchListItem) -> Bool {
        switch item {
        case .serverRow, .unavailable: true
        default: false
        }
    }

    /// Whether the row of `item` shows a button that can be pressed now: the server row offering its search or Try
    /// Again, or the unavailable state's Try Again.
    private func rowOffersPress(_ item: SearchListItem) -> Bool {
        switch item {
        case .serverRow(let state):
            switch state {
            case .offered(let enabled): enabled
            case .failed: true
            case .searching, .noneFound: false
            }
        case .unavailable: true
        default: false
        }
    }

    /// Choosing a result opens it beside the card and marks it chosen. The chosen result selected again after a reload
    /// is only marked, unless its card now says it is a thread reply opened in the main timeline: it opens in its thread.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard items.indices.contains(row) else {
            markChosen()
            return
        }
        let item = items[row]
        if reselecting {
            if case .message(let card) = item, card.thread != chosenThread, chosenShown {
                open(item: item)
            }
            markChosen()
            return
        }
        open(item: item)
        markChosen()
    }

    /// Marks the chosen card, row and tile: a card, document or tile by the chosen event, a conversation row by the list's
    /// selection (a conversation opens with no event chosen), and the server or unavailable row the arrows are on.
    private func markChosen() {
        let selected = table.selectedRow
        table.enumerateAvailableRowViews { view, row in
            if let card = view as? SearchMessageCardView {
                card.chosen = card.card.hit.event == chosen
            }
            if let tiles = view as? SearchVisualsRowView {
                tiles.chosen = chosen
            }
            if let conversation = view as? SearchConversationRowView {
                conversation.chosen = row == selected
            }
            if let document = view as? SearchDocumentRowView {
                document.chosen = document.file.event == chosen
            }
            if let result = view as? SearchRowView, items.indices.contains(row) {
                result.keyboardChosen = row == selected && Self.pressesOnReturn(items[row])
            }
        }
    }

    /// Try Again of the unavailable state runs the query again.
    @objc private func retryQuery(_ sender: NSButton) {
        search(query, scope: scope)
    }
}

/// What the results list's hover is on: a result, by what it shows (never a row index, which a reload moves).
nonisolated package enum SearchHoverTarget: Hashable, Sendable {
    /// A message card.
    case message(EventId)
    /// A conversation row.
    case conversation(RoomId)
    /// A document row.
    case document(EventId)
    /// A photo or video tile.
    case tile(EventId)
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
        if coverage.isComplete {
            self = .complete
        } else if coverage.history == .gapsRemain || coverage.unreachable > 0 {
            self = .partialHistory
        } else {
            self = .stillIndexing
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

/// The results list: Space on a chosen file opens Quick Look over the tab's files (3.6.5) rather than type-selecting.
final class SearchResultsTableView: NSTableView {
    /// Space: true when it opened Quick Look.
    var spacePressed: () -> Bool = { false }

    /// Space opens Quick Look on a file; every other key is the table's.
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty, spacePressed() {
            return
        }
        super.keyDown(with: event)
    }

    /// The loaded row views are the table's accessibility children, one element per result, header and note, each
    /// labelled (DESIGN.md 3.32.2, "Search Results"): the rows are row views with no cell views, and AppKit's own row
    /// proxies expose only cell views, so VoiceOver found the list empty.
    // No `accessibilityChildren` override: AppKit serves the table's rows to VoiceOver as rows of its own, each holding
    // the row view as its cell, which reads through its `RowPressTarget` (`SearchRowView`). Answering the row views
    // here read as an empty table out of process.
}

/// A result count as it is announced: for which words, in which scope, how many.
nonisolated struct SpokenCount: Equatable {
    /// The query.
    let query: String
    /// Its scope.
    let scope: SearchScopeChoice
    /// The results of every tab.
    let count: Int
}
