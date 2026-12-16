package import FabricCore
package import FabricProtocol
package import FabricE2EE
package import FabricRuntime
package import FabricStore
package import FabricSync
package import Foundation
internal import Observation

/// The room list of one account (ES 1.8.4): items in `RoomListOrder` order with their diff, the stream freshness and
/// its standing (ES 1.8.3), the filter and how far the list is loaded.
///
/// The first read is DC's first page of 60 rows (DC 2.7); `loadMore()` grows the page as the view scrolls toward
/// the end, up to `PageLimit.maximum`. Every update arrives through the per-frame pipeline of `LiveQuery`, so a
/// catch-up of hundreds of commits is one application per frame (BB-A8). The model holds one page of items (about
/// a kilobyte per room, C77) and no per-room objects.
///
/// ```swift
/// let list = RoomListModel(own: device, reader: pool, feed: feed, scheduler: scheduler, freshness: board)
/// list.setFilter(.unread)
/// table.apply(list.diff)
/// ```
package final class RoomListModel: Observable {
    /// The rows a page grows by.
    package static let pageRows = 60

    /// The account.
    package let account: AccountKey
    /// The live query.
    private let query: LiveQuery<RoomListDefinition>
    /// The freshness reports.
    private let board: FreshnessBoard
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The freshness listener.
    private let tasks: ModelTasks
    /// What is shown.
    private var storedContent = RoomListContent.loading
    /// Read commands for rows chosen from this list, until the store reflects their new state.
    private var openingsRead: [RoomId: OpeningRead] = [:]
    /// The query parameters that produced the loaded page.
    private var loadedParameters: RoomListParameters?
    /// A selected prefetch can be newer than the live query. Its own latch covers the handoff.
    private var selectedPageChanges: CommitLatch?
    /// Keep one snapshot per recent scope, replacing it as the viewport loads more rows.
    private var recentPages = RecencyStore<RoomListFilter, (parameters: RoomListParameters, page: LoadedRoomList)>(capacity: 6)
    private var preparedPage: (RoomListParameters, LoadedRoomList, CommitLatch)?
    private var preparingPage: RoomListParameters?
    /// The parameters of the most recent failing read, while its result is still shown.
    private var failedFilter: RoomListFilter?
    /// The freshness shown beside the list.
    private var storedFreshness: StreamFreshness
    /// The standing the freshness comes from.
    private var storedStanding: StreamStanding
    /// The standing of the room snapshots.
    private var storedBootstrap: SnapshotStanding

    /// The list of `own`'s account, read through `reader` and refreshed by `feed`'s commits at `scheduler`'s frames.
    package init(
        own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, freshness board: FreshnessBoard,
        locale: Locale = .autoupdatingCurrent
    ) {
        tasks = ModelTasks(census: feed.census)
        let account = own.account
        self.account = account
        self.board = board
        let standing = board.standing(of: account)
        storedStanding = standing
        storedFreshness = standing.freshness
        storedBootstrap = board.bootstrap(of: account)
        query = LiveQuery(
            definition: RoomListDefinition(own: own),
            parameters: RoomListParameters(filter: .all, rows: .roomListFirstPage, locale: locale), reader: reader,
            feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
        let changes = board.changes(of: account)
        tasks.spawn { [weak self] in
            for await _ in changes {
                self?.refreshFreshness()
            }
        }
    }

    /// What the list shows.
    package var content: RoomListContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// Sidebar rows, reflecting a conversation choice immediately while keeping the raw page for timeline anchoring.
    package var presentedItems: [RoomListItem] {
        let items = content.items
        guard !openingsRead.isEmpty else { return items }
        return items.map { item in
            openingsRead[item.id]?.matches(item) == true ? item.presentingRead() : item
        }
    }

    /// Clears this row for display and captures the store version the choice can mark as read.
    package func startOpeningRead(_ room: RoomId) -> CommitSeq? {
        let page: LoadedRoomList
        switch storedContent {
        case .loaded(let loaded), .failedKeeping(let loaded, _): page = loaded
        case .loading, .failed: return nil
        }
        guard let item = page.output.items.first(where: { $0.id == room }), item.standing == .member,
              item.badge != .none, item.badge != .notCounted, openingsRead[room]?.matches(item) != true else { return nil }
        let commit = page.version.commitSeq
        registrar.withMutation(of: self, keyPath: \.content) { openingsRead[room] = OpeningRead(row: item, commit: commit) }
        return commit
    }

    /// Restores the store's row if submission fails or its result never reaches this page.
    package func finishOpeningRead(_ room: RoomId, through commit: CommitSeq) {
        guard openingsRead[room]?.commit == commit else { return }
        registrar.withMutation(of: self, keyPath: \.content) { openingsRead[room] = nil }
    }

    /// Tag choices for the account, even while a space or a filtered list has no matching rooms.
    package var accountTags: [UserTag] {
        switch content {
        case .loaded(let read), .failedKeeping(let read, _): read.output.accountTags
        case .loading, .failed: []
        }
    }

    /// The account's stream freshness, rendered with the list (STARTUP-06).
    package var freshness: StreamFreshness {
        registrar.access(self, keyPath: \.freshness)
        return storedFreshness
    }

    /// The account's stream standing (ES 1.8.3): the freshness with why it may not be current, which the window's footer
    /// words (DESIGN.md 3.20.2): the server out of reach while the network is up, or no network path.
    package var standing: StreamStanding {
        registrar.access(self, keyPath: \.standing)
        return storedStanding
    }

    /// The standing of the account's room snapshots (DC 6.5), which the footer words when the server is too slow to send
    /// them.
    package var bootstrap: SnapshotStanding {
        registrar.access(self, keyPath: \.bootstrap)
        return storedBootstrap
    }

    /// The current filter.
    package var filter: RoomListFilter {
        registrar.access(self, keyPath: \.filter)
        return query.parameters.filter
    }

    /// The current space whose scoped read failed, even if its previous content is still usable.
    package var failedSpace: RoomId? {
        registrar.access(self, keyPath: \.content)
        guard case .space(let room)? = failedFilter, filter == failedFilter else { return nil }
        return room
    }

    /// A cached badge can decide a room's opening position only after all pending changes have been applied.
    package var hasCurrentPage: Bool {
        guard case .loaded = storedContent, loadedParameters?.filter == filter else { return false }
        if let selectedPageChanges { return !selectedPageChanges.isSet }
        return query.hasCurrentOutput
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Home sorts rooms into sections after paging. Replaying a shorter prefix would move already
    /// visible rooms twice. Refresh the same depth, even if another option prevents snapshot reuse.
    private func destination(_ filter: RoomListFilter) -> (RoomListParameters, LoadedRoomList?) {
        let current = query.parameters
        let cached = recentPages.touch(filter)
        let next = RoomListParameters(filter: filter, rows: cached?.parameters.rows ?? .roomListFirstPage,
                                      locale: current.locale, unreadRows: current.unreadRows, revealedRoom: current.revealedRoom)
        return (next, cached?.parameters == next ? cached?.page : nil)
    }

    /// Draws the last compatible page immediately and always starts a live read for this scope.
    @discardableResult
    package func setFilter(_ filter: RoomListFilter) -> Bool {
        guard filter != query.parameters.filter else { return false }
        let (next, cached) = destination(filter)
        var hasPage = false
        registrar.withMutation(of: self, keyPath: \.filter) {
            selectedPageChanges = nil
            if let (parameters, page, dirty) = preparedPage, parameters == next {
                registrar.withMutation(of: self, keyPath: \.content) {
                    storedContent = .loaded(page)
                    loadedParameters = dirty.isSet ? nil : next
                    selectedPageChanges = dirty
                }
                hasPage = true
                preparedPage = nil
            } else if let cached {
                registrar.withMutation(of: self, keyPath: \.content) {
                    storedContent = .loaded(cached)
                    loadedParameters = nil
                }
                hasPage = true
            }
            query.update(next, readImmediately: !hasPage)
            failedFilter = nil
        }
        return hasPage
    }

    /// Prepares another rail view at its last loaded depth without disturbing the displayed list.
    @discardableResult
    package func prepareFilter(_ filter: RoomListFilter) async -> RoomListOutput? {
        guard filter != query.parameters.filter, preparingPage == nil else { return nil }
        let (next, cached) = destination(filter)
        // A cached page can paint the list but can't vouch for a room's read position. Use the
        // time before selection to get a checked snapshot, including changes since the last visit.
        if let entry = preparedPage, entry.0 == next, !entry.2.isSet { return entry.1.output }
        preparingPage = next
        defer { preparingPage = nil }
        guard let (snapshot, dirty) = await query.prepare(next) else { return cached?.output }
        guard query.parameters.filter != filter else { return nil }
        preparedPage = (next, LoadedRoomList(output: snapshot.value, version: snapshot.version), dirty)
        return snapshot.value
    }

    /// Whether the read adds the unread rooms past its page, for the sidebar's Unread filter and collapsed sections.
    package var unreadRows: Bool {
        query.parameters.unreadRows
    }

    /// Whether the sidebar's Unread filter is on or a section is collapsed, so the read adds the unread rooms past its
    /// page (DESIGN.md 3.4.3, 3.5.7).
    package func setUnreadRows(_ on: Bool) {
        let current = query.parameters
        guard current.unreadRows != on else {
            return
        }
        query.update(RoomListParameters(filter: current.filter, rows: current.rows, locale: current.locale, unreadRows: on,
                                        revealedRoom: current.revealedRoom))
    }

    /// Keeps a newly created or joined room in the sidebar while it is the selected conversation.
    package func revealRoom(_ room: RoomId) {
        let current = query.parameters
        guard current.revealedRoom != room else { return }
        query.update(RoomListParameters(filter: current.filter, rows: current.rows, locale: current.locale, unreadRows: current.unreadRows,
                                        revealedRoom: room))
    }

    /// Grows the page by `pageRows` when more rows exist.
    package func loadMore() {
        let current = query.parameters
        guard loadedParameters == current, case .loaded(let loaded) = storedContent, case .available = loaded.output.more else {
            return
        }
        query.update(
            RoomListParameters(filter: current.filter, rows: current.rows.growing(by: Self.pageRows), locale: current.locale, unreadRows: current.unreadRows,
                               revealedRoom: current.revealedRoom))
    }

    /// Reads again at the next frame (after a failure).
    package func refresh() {
        query.refresh()
    }

    /// Takes one application of the query.
    private func applied(_ application: QueryApplication<RoomListOutput>) {
        let next: RoomListContent =
            switch (application, storedContent) {
            case (.output(let output, let version), _): .loaded(LoadedRoomList(output: output, version: version))
            case (.failure(let failure), .loaded(let loaded)): .failedKeeping(loaded, failure)
            case (.failure(let failure), .failedKeeping(let loaded, _)): .failedKeeping(loaded, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
            selectedPageChanges = nil
            if case .output(let output, let version) = application {
                if !openingsRead.isEmpty {
                    for item in output.items {
                        if let pending = openingsRead[item.id], pending.commit < version.commitSeq, !pending.matches(item) {
                            openingsRead[item.id] = nil
                        }
                    }
                }
                let parameters = query.parameters
                loadedParameters = parameters
                recentPages.set((parameters, LoadedRoomList(output: output, version: version)), for: parameters.filter)
            }
            switch next {
            case .failed, .failedKeeping: failedFilter = query.parameters.filter
            case .loading, .loaded: failedFilter = nil
            }
        }
        refreshFreshness()
    }

    /// Shows the board's standing and freshness when they changed.
    private func refreshFreshness() {
        let bootstrap = board.bootstrap(of: account)
        if bootstrap != storedBootstrap {
            registrar.withMutation(of: self, keyPath: \.bootstrap) {
                storedBootstrap = bootstrap
            }
        }
        let standing = board.standing(of: account)
        guard standing != storedStanding else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.standing) {
            storedStanding = standing
        }
        let current = standing.freshness
        guard current != storedFreshness else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.freshness) {
            storedFreshness = current
        }
    }
}

/// The badge and activity shown when the person chose the row. New activity can make the room unread again.
private struct OpeningRead {
    let row: RoomListItem
    let commit: CommitSeq

    func matches(_ item: RoomListItem) -> Bool {
        item.badge == row.badge && item.activity == row.activity && item.preview == row.preview
    }
}

/// What the room list shows.
package enum RoomListContent {
    /// The first read has not finished.
    case loading
    /// A page.
    case loaded(LoadedRoomList)
    /// The last read failed; the page before it stays shown.
    case failedKeeping(LoadedRoomList, StoreFailure)
    /// The first read failed: a visible error state, never an empty list (C81).
    case failed(StoreFailure)

    /// The items shown, empty while loading or after a first failure.
    package var items: [RoomListItem] {
        switch self {
        case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.output.items
        case .loading, .failed: []
        }
    }
}

/// A page of the room list with the store version it reflects.
package struct LoadedRoomList {
    /// The items, their diff from the page before, and whether more follow.
    package let output: RoomListOutput
    /// The store version the page was read at.
    package let version: StoreVersion
}
