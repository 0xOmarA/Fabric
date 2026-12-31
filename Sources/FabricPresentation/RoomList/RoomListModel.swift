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
/// table.apply(list.items)
/// ```
package final class RoomListModel: Observable {
    /// The rows a page grows by.
    package static let pageRows = 60

    package let account: AccountKey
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
    private var storedBootstrap: SnapshotStanding

    /// The list of `own`'s account, read through `reader` and refreshed by `feed`'s commits at `scheduler`'s frames.
    package init(
        own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, freshness board: FreshnessBoard,
        locale: Locale = .autoupdatingCurrent
    ) {
        tasks = ModelTasks(taskActivity: feed.taskActivity)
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

    /// The transcript shares the same pending acknowledgement as the chosen row.
    package func isOpeningRead(_ room: RoomId) -> Bool {
        registrar.access(self, keyPath: \.content)
        return openingsRead[room] != nil
    }

    /// Clears this row for display and captures the store version the choice can mark as read.
    package func startOpeningRead(_ room: RoomId) -> CommitSeq? {
        let page: LoadedRoomList
        switch storedContent {
        case .loaded(let loaded), .failedKeeping(let loaded, _): page = loaded
        case .loading, .failed: return nil
        }
        guard let item = page.value.items.first(where: { $0.id == room }), item.standing == .member,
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
        case .loaded(let read), .failedKeeping(let read, _): read.value.accountTags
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
        var next = cached?.parameters ?? RoomListParameters(filter: filter, rows: .roomListFirstPage, locale: current.locale)
        next.unreadRows = current.unreadRows
        next.revealedRoom = current.revealedRoom
        return (next, cached?.parameters == next ? cached?.page : nil)
    }

    /// A new DM moves its author to the top. Showing an old order even for a
    /// frame can put someone else under the next click. Reuse only a checked
    /// page there, or read immediately while the previous view is still intact.
    /// Restoring a draft also depends on the current last message.
    @discardableResult
    package func setFilter(_ filter: RoomListFilter, requiringCurrent: Bool = false) -> Bool {
        guard filter != query.parameters.filter else { return false }
        let (next, cached) = destination(filter)
        let mayUsePrevious = filter != .people && !requiringCurrent
        var hasPage = false
        registrar.withMutation(of: self, keyPath: \.filter) {
            selectedPageChanges = nil
            if let (parameters, page, dirty) = preparedPage, parameters == next, mayUsePrevious || !dirty.isSet {
                registrar.withMutation(of: self, keyPath: \.content) {
                    storedContent = .loaded(page)
                    loadedParameters = dirty.isSet ? nil : next
                    selectedPageChanges = dirty
                }
                hasPage = true
                preparedPage = nil
            } else if mayUsePrevious, let cached {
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

    /// A history step can switch to the wide list and its conversation in
    /// one turn when the prepared order is still current.
    package var directMessagesPrepared: Bool {
        guard let (parameters, _, dirty) = preparedPage, parameters.filter == .people, !dirty.isSet else { return false }
        return parameters == destination(.people).0
    }

    /// Prepares another rail view at its last loaded depth without disturbing the displayed list.
    @discardableResult
    package func prepareFilter(_ filter: RoomListFilter) async -> RoomListOutput? {
        guard filter != query.parameters.filter, preparingPage == nil else { return nil }
        let (next, cached) = destination(filter)
        // A cached page can paint the list but can't vouch for a room's read position. Use the
        // time before selection to get a checked snapshot, including changes since the last visit.
        if let entry = preparedPage, entry.0 == next, !entry.2.isSet { return entry.1.value }
        preparingPage = next
        defer { preparingPage = nil }
        guard let (snapshot, dirty) = await query.prepare(next) else { return cached?.value }
        guard query.parameters.filter != filter else { return nil }
        preparedPage = (next, snapshot, dirty)
        return snapshot.value
    }

    /// Whether the read adds the unread rooms past its page, for the sidebar's Unread filter and collapsed sections.
    package var unreadRows: Bool {
        query.parameters.unreadRows
    }

    /// Whether the sidebar's Unread filter is on or a section is collapsed, so the read adds the unread rooms past its
    /// page (DESIGN.md 3.4.3, 3.5.7).
    package func setUnreadRows(_ on: Bool) {
        var next = query.parameters
        guard next.unreadRows != on else { return }
        next.unreadRows = on
        query.update(next)
    }

    /// Keep a joined room in the sidebar even when it lies beyond the loaded
    /// page. A distant jump can request its neighbours in this same read.
    package func revealRoom(_ room: RoomId, includingNeighbours: Bool = false) {
        var next = query.parameters
        guard next.revealedRoom != room else { return }
        if includingNeighbours, loadedParameters == next, case .loaded(let page) = storedContent, page.value.more == .available {
            next.rowCount += PageLimit.maximum
        }
        next.revealedRoom = room
        query.update(next)
    }

    /// The compact sidebar rereads a longer prefix, not an independent page.
    /// Grow it geometrically to avoid applying every intervening prefix during
    /// a long scroll. Search and filters can use a full page at once.
    package func loadMore(fullPage: Bool = false, compact: Bool = false) {
        var next = query.parameters
        guard loadedParameters == next, case .loaded(let loaded) = storedContent, case .available = loaded.value.more else {
            return
        }
        let growth = compact ? max(next.rowCount, 2 * Self.pageRows) : Self.pageRows
        next.rowCount += fullPage ? PageLimit.maximum : min(growth, PageLimit.maximum)
        query.update(next)
    }

    /// A wider prefix of these same rows is on its way. A failed read
    /// still leaves the sidebar free to reveal a row it already has.
    package var extendingPage: Bool {
        guard case .loaded = storedContent, let loadedParameters, loadedParameters.filter == filter else { return false }
        return loadedParameters.rowCount < query.parameters.rowCount
    }

    /// Reads again at the next frame (after a failure).
    package func refresh() {
        query.refresh()
    }

    /// Takes one application of the query.
    private func applied(_ application: QueryApplication<RoomListOutput>) {
        let next = storedContent.applying(application, load: LoadedRoomList.init)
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
                recentPages.set((parameters, LoadedRoomList(value: output, version: version)), for: parameters.filter)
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

package typealias RoomListContent = QueryContent<LoadedRoomList>

extension QueryContent where Value == LoadedRoomList {
    /// The items shown, empty while loading or after a first failure.
    package var items: [RoomListItem] {
        displayed?.value.items ?? []
    }
}

/// A page of the room list with the store version it reflects.
package typealias LoadedRoomList = Versioned<RoomListOutput>
