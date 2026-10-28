package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import FabricJSON
internal import Observation

/// One room's (or thread's) timeline as the table shows it (ES 1.8.5): a bounded window of rows with their diff,
/// the outgoing echoes after the live end, the stream freshness, and the history demands the view expresses.
///
/// The window holds at most 400 rows, read in pages of 100 (DC 7.8): scrolling up first grows the window at the
/// live end, then moves it, so far rows leave memory without leaving the store (timeline mode 13, C77). A gap at the
/// top asks DC's pagination controller for history, one request at a time; the page arrives as a commit and the
/// window updates through the per-frame pipeline like any other change. Echoes come from the outgoing repository and
/// render after the live end, keeping their transaction identity until the placed event replaces them (DC 7.7). A
/// reply whose target the store lacks quotes a placeholder, and the model asks the account's `EventLoader` for the
/// target once per window (DC 8.6, 8.8); the fetched event arrives as a commit and the quote resolves at the next
/// frame, as does a remembered `notFound` or `forbidden`. A window focused on an event (a permalink, a search result)
/// reads the event's own sequence, `main` or an island; an event the store has not placed is asked for once through
/// `PaginationDemand.focus`, whose `/context` island arrives as a commit (DC 7.5).
///
/// ```swift
/// let timeline = TimelineModel(context: context, room: room, thread: .main)
/// timeline.loadOlder()      // the view's top came within 1.5 screens of the window's top
/// table.apply(timeline.content)
/// ```
package final class TimelineModel: Observable {
    /// How many rows a visible-gap demand asks DC to add.
    package static let pageTarget = 30

    /// The account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// The main timeline or a thread.
    package let thread: ThreadSelection
    /// What the account may do, which decides the actions each row offers (ES 1.4.7).
    package let capabilities: LiveCapabilities
    /// What the account may do in the room under its power rules (DC 9.7), which decides the actions that redact,
    /// send or moderate (owner decision 15).
    package let roomCapabilities: RoomCapabilitiesModel
    /// The window's live query.
    private let query: LiveQuery<TimelineDefinition>
    /// Where history is asked for.
    private let pagination: any PaginationRequesting
    /// Where events the rows refer to but the store lacks are fetched by ID.
    private let events: any EventFetching
    /// Where echoes are read.
    private let echoSource: any EchoSource
    /// The freshness reports.
    private let board: FreshnessBoard
    /// The warm windows of recently shown rooms.
    private let warm: WarmTimelines
    /// Commits of outgoing items, which refresh the echoes.
    private let echoChanges: ChangeSubscription
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The listener, echo and pagination tasks.
    private let tasks = ModelTasks()
    /// What the window shows.
    private var storedContent = TimelineContent.loading
    /// The echo rows.
    private var storedEchoes: [TimelineItem] = []
    /// The backward history request.
    private var storedBackward = PaginationActivity.idle
    /// The freshness shown with the timeline.
    private var storedFreshness: StreamFreshness
    /// The number of the last echo read started.
    private var lastEchoRead: UInt64 = 0
    /// The number of the echo read shown.
    private var shownEchoRead: UInt64 = 0
    /// The reply targets whose fetch this model asked for and that have not answered yet.
    private var fetching: Set<EventId> = []
    /// Whether this model asked DC to place the event it is focused on.
    private var focusRequest = FocusRequest.notAsked

    /// The timeline of `room` in `context`'s account, starting at `anchor`.
    package init(context: TimelineContext, room: RoomId, thread: ThreadSelection, anchor: TimelineAnchor = .liveEnd) {
        account = context.account
        self.room = room
        self.thread = thread
        capabilities = context.capabilities
        roomCapabilities = RoomCapabilitiesModel(
            room: room, own: context.ownUser, reader: context.reader, feed: context.feed, scheduler: context.scheduler)
        pagination = context.pagination
        events = context.events
        echoSource = context.echoes
        board = context.freshness
        warm = context.warm
        storedFreshness = context.freshness.freshness(of: context.account)
        echoChanges = context.feed.subscribe([.outgoing])
        let warmWindow = anchor == .liveEnd ? context.warm.window(for: TimelineKey(account: context.account, room: room, thread: thread)) : nil
        if let warmWindow {
            storedContent = .loaded(warmWindow)
        }
        query = LiveQuery(
            definition: TimelineDefinition(own: context.own),
            parameters: TimelineParameters(room: room, thread: thread, anchor: anchor, rows: .page, formatter: context.formatter),
            reader: context.reader, feed: context.feed, scheduler: context.scheduler,
            shown: warmWindow.map { .shown($0.output) } ?? .nothingShown)
        query.start { [weak self] application in
            self?.applied(application)
        }
        let echoWakeups = echoChanges.wakeups
        tasks.spawn { [weak self] in
            await self?.refreshEchoes()
            for await _ in echoWakeups {
                await self?.refreshEchoes()
            }
        }
        let freshnessChanges = context.freshness.changes(of: context.account)
        tasks.spawn { [weak self] in
            for await _ in freshnessChanges {
                self?.refreshFreshness()
            }
        }
    }

    /// What the window shows.
    package var content: TimelineContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// The echo rows, shown after the window while it reaches the live end.
    package var echoes: [TimelineItem] {
        registrar.access(self, keyPath: \.echoes)
        return storedEchoes
    }

    /// The rows the table shows: the window, then the echoes when the window ends at the live end.
    package var rows: [TimelineItem] {
        guard case .loaded(let loaded) = content else {
            return content.items
        }
        switch loaded.output.liveEdge {
        case .continuous, .gapAtEnd, .sealed:
            let placed = Set(loaded.output.items.map(\.id))
            return loaded.output.items + echoes.filter { !Self.isPlaced($0, among: placed) }
        case .notAtLiveEnd:
            return loaded.output.items
        }
    }

    /// Whether an echo's event is already a row of the window (sent and placed, its row not yet reconciled).
    private static func isPlaced(_ echo: TimelineItem, among placed: Set<TimelineRowID>) -> Bool {
        guard case .outgoing(let item) = echo.content, case .sent(let event) = item.phase else {
            return false
        }
        return placed.contains(.item(.event(event)))
    }

    /// The backward history request.
    package var backward: PaginationActivity {
        registrar.access(self, keyPath: \.backward)
        return storedBackward
    }

    /// The account's stream freshness, rendered with the timeline (STARTUP-06).
    package var freshness: StreamFreshness {
        registrar.access(self, keyPath: \.freshness)
        return storedFreshness
    }

    /// The cache key of this timeline.
    package var key: TimelineKey {
        TimelineKey(account: account, room: room, thread: thread)
    }

    /// Where the window sits.
    package var anchor: TimelineAnchor {
        query.parameters.anchor
    }

    /// The window's row count.
    package var windowRows: TimelineRows {
        query.parameters.rows
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count + query.runningTasks
    }

    /// The view's top came near the window's top: fill a gap, grow the window, or move it toward older rows.
    package func loadOlder() {
        guard case .loaded(let loaded) = storedContent else {
            return
        }
        let parameters = query.parameters
        switch loaded.output.older {
        case .gap(let gap):
            requestHistory(gap)
        case .stored where parameters.rows != .maximum && parameters.anchor == .liveEnd:
            query.update(parameters.moved(to: .liveEnd, rows: parameters.rows.grown))
        case .stored:
            guard let cursor = Self.mainCursor(in: loaded.output.cursors, at: TimelineRows.maximum.value - TimelineRows.page.value) else {
                return
            }
            query.update(parameters.moved(to: .before(cursor), rows: .maximum))
        case .boundary, .nothingStored:
            return
        }
    }

    /// The view's bottom came near the window's bottom while the window does not reach the live end: move the window
    /// toward newer rows.
    package func loadNewer() {
        guard case .loaded(let loaded) = storedContent, case .notAtLiveEnd = loaded.output.liveEdge,
            let cursor = Self.mainCursor(in: loaded.output.cursors, at: TimelineRows.page.value - 1)
        else {
            return
        }
        query.update(query.parameters.moved(to: .after(cursor), rows: .maximum))
    }

    /// Shows the newest rows again (Jump to Latest).
    package func jumpToLatest() {
        query.update(query.parameters.moved(to: .liveEnd, rows: .page))
    }

    /// Shows the rows around `event` (a permalink, a search result), wherever the store placed it; an event the store
    /// has not placed is asked for once (DC 7.5). Focusing again on the event the window is already focused on reads
    /// again, so an event a failed request left unplaced is asked for once more rather than only at the next commit.
    package func focus(on event: EventId) {
        focusRequest = .notAsked
        let focused = query.parameters.moved(to: .around(event), rows: .maximum)
        if focused == query.parameters {
            query.refresh()
        } else {
            query.update(focused)
        }
    }

    /// Reads again at the next frame (after a failure); a focused event still not placed is asked for again.
    package func refresh() {
        focusRequest = .notAsked
        query.refresh()
    }

    /// Asks DC to place the focused event when the window does not show it (DC 7.5): served from the store when the
    /// event is placed in any sequence, otherwise one `/context` request whose island arrives as a commit, which the
    /// window then reads like any other change. Asked once per focus: a failed request is asked again by the next
    /// `focus(on:)` or `refresh()`, never by every commit.
    private func placeFocusedEvent(missingFrom items: [TimelineItem]) {
        guard case .around(let event) = query.parameters.anchor, case .main = thread, focusRequest != .asked(event),
            !items.contains(where: { $0.id == .item(.event(event)) })
        else {
            return
        }
        focusRequest = .asked(event)
        let pagination = pagination
        let room = room
        tasks.spawn {
            _ = await pagination.paginate(.focus(room, event))
        }
    }

    /// Asks DC to fill `gap`, unless a backward request is in flight: a room gap through `/messages`, a thread gap
    /// through `/relations` (DC 8.5).
    private func requestHistory(_ gap: HistoryGap) {
        guard case .idle = storedBackward, let target = try? VisibleItemTarget(Self.pageTarget) else {
            return
        }
        setBackward(.loading(gap))
        let pagination = pagination
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(gap.demand(target: target))
            self?.paginated(result, gap: gap)
        }
    }

    /// Takes the end of a history request; the pages themselves arrived as commits.
    private func paginated(_ result: PaginationResult, gap: HistoryGap) {
        setBackward(PaginationActivity.after(result, of: gap))
    }

    /// Replaces the backward request state.
    private func setBackward(_ activity: PaginationActivity) {
        registrar.withMutation(of: self, keyPath: \.backward) {
            storedBackward = activity
        }
    }

    /// Takes one application of the window's query.
    private func applied(_ application: QueryApplication<TimelineOutput>) {
        let next: TimelineContent =
            switch (application, storedContent) {
            case (.output(let output, let version), _): .loaded(LoadedTimeline(output: output, version: version))
            case (.failure(let failure), .loaded(let loaded)): .failedKeeping(loaded, failure)
            case (.failure(let failure), .failedKeeping(let loaded, _)): .failedKeeping(loaded, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        if case .failing = storedBackward, case .loaded(let loaded) = next, case .gap = loaded.output.older {
            setBackward(.idle)
        }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
        if case .loaded(let loaded) = next, query.parameters.anchor == .liveEnd {
            warm.remember(loaded, for: key)
        }
        if case .loaded(let loaded) = next {
            fetchMissingTargets(of: loaded.output.items)
            placeFocusedEvent(missingFrom: loaded.output.items)
        }
        refreshFreshness()
    }

    /// Asks the loader for every reply target the rows quote as missing and still to be fetched, unless this model's
    /// request for it has not answered (DC 8.8); the answer arrives as a commit, so only the bookkeeping waits here.
    private func fetchMissingTargets(of items: [TimelineItem]) {
        for target in Self.missingTargets(of: items) where !fetching.contains(target) {
            fetching.insert(target)
            let events = events
            let room = room
            tasks.spawn { [weak self] in
                _ = await events.fetch(target, in: room)
                self?.fetching.remove(target)
            }
        }
    }

    /// The reply targets of `items` that are missing and need a fetch, each once, in row order, whatever the replying
    /// row's content kind (a text, media, sticker, location or poll reply).
    private static func missingTargets(of items: [TimelineItem]) -> [EventId] {
        var seen: Set<EventId> = []
        return items.compactMap { item -> EventId? in
            guard case .to(let quote) = item.content.reply, case .missing(let missing) = quote.target,
                missing.needsFetch, seen.insert(quote.event).inserted
            else {
                return nil
            }
            return quote.event
        }
    }

    /// Reads the echoes and shows them unless a later read was shown first.
    private func refreshEchoes() async {
        lastEchoRead &+= 1
        let number = lastEchoRead
        let items: [OutgoingItem]
        do throws(StoreFailure) {
            items = try await echoSource.echoes(in: room)
        } catch {
            return
        }
        guard number > shownEchoRead else {
            return
        }
        shownEchoRead = number
        let rows = items.filter(isInThisTimeline).compactMap(Self.echo)
        guard rows != storedEchoes else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.echoes) {
            storedEchoes = rows
        }
    }

    /// Whether an outgoing item goes into this timeline.
    private func isInThisTimeline(_ item: OutgoingItem) -> Bool {
        switch (item.thread, thread) {
        case (.main, .main): true
        case (.thread(let root), .thread(let shown)): root == shown
        case (.main, .thread), (.thread, .main): false
        }
    }

    /// The echo row of an outgoing item that shows as a row: messages, media, stickers and polls; reactions, edits
    /// and redactions show on the rows they change instead, and verification events through their flow (EI 1.24).
    private static func echo(_ item: OutgoingItem) -> TimelineItem? {
        switch item.kind {
        case .message, .media, .sticker, .poll, .location:
            let body: UserText? = if case .string(let text)? = item.content["body"] { UserText(text) } else { nil }
            let echo = OutgoingEchoItem(transaction: item.transaction, kind: item.kind, body: body, phase: item.phase, queue: item.queue)
            return TimelineItem(id: .item(.outgoing(item.transaction)), content: .outgoing(echo))
        case .reaction, .edit, .redaction, .stateChange, .callSignal, .verification:
            return nil
        }
    }

    /// The main-sequence cursor at `index` of the window, clamped to its last row.
    private static func mainCursor(in cursors: [RowCursorPosition], at index: Int) -> WindowCursor? {
        guard !cursors.isEmpty, case .main(let cursor) = cursors[min(index, cursors.count - 1)] else {
            return nil
        }
        return cursor
    }

    /// Shows the board's freshness when it changed.
    private func refreshFreshness() {
        let current = board.freshness(of: account)
        guard current != storedFreshness else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.freshness) {
            storedFreshness = current
        }
    }
}

extension TimelineContext {
    /// This device of the account as EI names it.
    package var own: OwnDevice {
        OwnDevice(user: ownUser, device: ownDevice, account: account)
    }
}

/// Whether a timeline asked DC to place the event it is focused on (DC 7.5).
private enum FocusRequest: Equatable {
    /// Not asked since the last focus or refresh.
    case notAsked
    /// Asked for this event.
    case asked(EventId)
}

/// Everything a timeline of one account reads from: built once per account by the composition root.
package struct TimelineContext {
    /// The account.
    package let account: AccountKey
    /// The account's own user.
    package let ownUser: UserId
    /// This device, whose trust decides the authenticity decrypted rows carry (EI 1.23).
    package let ownDevice: DeviceId
    /// The reader hop.
    package let reader: any SnapshotReading
    /// The account store's change feed.
    package let feed: ChangeFeed
    /// Where frames come from.
    package let scheduler: any FrameScheduling
    /// Where history is asked for.
    package let pagination: any PaginationRequesting
    /// Where reply targets the store lacks are fetched by ID.
    package let events: any EventFetching
    /// Where echoes are read.
    package let echoes: any EchoSource
    /// The freshness reports.
    package let freshness: FreshnessBoard
    /// The warm windows of recently shown rooms.
    package let warm: WarmTimelines
    /// The formatter of times and days.
    package let formatter: TimeFormatter
    /// What the account may do (ES 1.4.7): the rows offer only the actions it allows.
    package let capabilities: LiveCapabilities

    /// A context from its parts; a full account's unless `capabilities` says otherwise.
    package init(
        account: AccountKey, ownUser: UserId, ownDevice: DeviceId, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling,
        pagination: any PaginationRequesting, events: any EventFetching, echoes: any EchoSource, freshness: FreshnessBoard, warm: WarmTimelines,
        formatter: TimeFormatter, capabilities: LiveCapabilities = LiveCapabilities(.member)
    ) {
        self.capabilities = capabilities
        self.account = account
        self.ownUser = ownUser
        self.ownDevice = ownDevice
        self.reader = reader
        self.feed = feed
        self.scheduler = scheduler
        self.pagination = pagination
        self.events = events
        self.echoes = echoes
        self.freshness = freshness
        self.warm = warm
        self.formatter = formatter
    }
}

/// What a timeline shows.
package enum TimelineContent {
    /// The first read has not finished.
    case loading
    /// A window.
    case loaded(LoadedTimeline)
    /// The last read failed; the window before it stays shown.
    case failedKeeping(LoadedTimeline, StoreFailure)
    /// The first read failed: a visible error state (C81).
    case failed(StoreFailure)

    /// The window's rows, empty while loading or after a first failure.
    package var items: [TimelineItem] {
        switch self {
        case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.output.items
        case .loading, .failed: []
        }
    }
}

/// A window with the store version it reflects.
package struct LoadedTimeline {
    /// The rows, their diff, the live end and what lies before.
    package let output: TimelineOutput
    /// The store version the window was read at.
    package let version: StoreVersion
}

/// Where a history request stands (the gap row's "Load missing messages" with progress, ES 1.8.5).
package enum PaginationActivity: Equatable {
    /// No request in flight.
    case idle
    /// Filling this gap.
    case loading(HistoryGap)
    /// The last request failed with this class; the next scroll asks again.
    case failing(HistoryGap, FailureClass)
    /// The server cannot fill this gap ("history unavailable here").
    case unavailable(HistoryGap)

    /// The state after a request into `gap` ended with `result`: idle unless the gap failed or cannot be filled.
    package static func after(_ result: PaginationResult, of gap: HistoryGap) -> PaginationActivity {
        switch result {
        case .paged, .nothingToFill, .focused: .idle
        case .unavailable(let unavailable): .unavailable(.room(unavailable))
        case .failing(let failing, let failure): .failing(.room(failing), failure)
        case .threadFailing(let failing, let failure): .failing(.thread(failing), failure)
        case .storeFailed: .failing(gap, .storageTransient)
        }
    }
}

extension HistoryGap {
    /// The demand that fills this gap for a view that wants `target` more rows.
    package func demand(target: VisibleItemTarget) -> PaginationDemand {
        switch self {
        case .room(let gap): .visibleGap(gap, targetVisibleItems: target)
        case .thread(let gap): .threadGap(gap, targetReplies: target)
        }
    }
}
