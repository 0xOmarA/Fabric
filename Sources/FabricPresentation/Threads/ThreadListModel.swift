package import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricSync
internal import Observation

/// The threads of a room (ES 1.8.2 inspector "threads"; DC 8.5): each root with its reply count and whether the user
/// took part, most recently active first, rebuilt from DC's thread summaries through the per-frame pipeline. Opening
/// one shows its timeline (`TimelineModel` with `.thread(root:)`).
///
/// The store knows only the threads whose replies sync or pagination brought, so the model asks the server's thread
/// list (`history`) when it starts, page after page until it fetched a page of rows (`pageRows`) or the server has no
/// more; each page commits roots and their latest replies, and the live query shows them. A request that cannot be
/// made (another process owns the account) or fails ends the fetch; the store's threads stay shown.
///
/// A thread exists once one reply is known, so a late joiner's thread can lack its root: the root shows as a
/// placeholder and the model asks the account's `EventLoader` for it (C89, DC 8.8); the fetched root arrives as a
/// commit and replaces the placeholder at the next frame, and a remembered `notFound` or `forbidden` says so.
///
/// ```swift
/// let threads = ThreadListModel(
///     room: room, own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, history: surface.threads,
///     events: surface.events)
/// ```
package final class ThreadListModel: Observable {
    /// The threads a page holds.
    package static let pageRows = 100

    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<ThreadListDefinition>
    /// Where roots the store lacks are fetched by ID.
    private let events: any EventFetching
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The server thread-list fetch and the fetches of missing roots.
    private let tasks = ModelTasks()
    /// The threads shown.
    private var storedThreads: ThreadListContent = .loading
    /// How the server thread-list fetch stands.
    private var storedFetch: ThreadFetch = .fetching
    /// The roots whose fetch by ID this model asked for and that have not answered yet.
    private var fetching: Set<EventId> = []

    /// The threads of `room`, fetching the server's thread list through `history` and missing roots through `events`.
    package init(
        room: RoomId, own: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        history: any ThreadHistoryRequesting, events: any EventFetching
    ) {
        self.room = room
        self.events = events
        query = LiveQuery(
            definition: ThreadListDefinition(own: own),
            parameters: ThreadListParameters(room: room, rows: PageRows(clamping: Self.pageRows), formatter: formatter), reader: reader,
            feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
        tasks.spawn { [weak self] in
            let ended = await Self.fetchServerThreads(of: room, through: history)
            self?.fetched(ended)
        }
    }

    /// How the server thread-list fetch stands.
    package var fetch: ThreadFetch {
        registrar.access(self, keyPath: \.fetch)
        return storedFetch
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count + query.runningTasks
    }

    /// The threads shown.
    package var content: ThreadListContent {
        registrar.access(self, keyPath: \.content)
        return storedThreads
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Fetches the server's thread list of `room` from its most recently active thread, one page at a time, until a
    /// page of rows was fetched, the server has no further page, or a request ends without a page; returns how it
    /// ended.
    private static func fetchServerThreads(of room: RoomId, through history: any ThreadHistoryRequesting) async -> ThreadFetch {
        var token: PaginationToken?
        var roots = 0
        var pages = 0
        while !Task.isCancelled {
            let result = await history.threadList(of: room, from: token)
            guard case .stored(let page) = result else {
                return .stopped(result)
            }
            pages += 1
            roots += page.roots.count
            guard let next = page.next, !page.roots.isEmpty, roots < pageRows else {
                return .complete(pages: pages)
            }
            token = next
        }
        return .fetching
    }

    /// Records how the fetch ended.
    private func fetched(_ ended: ThreadFetch) {
        registrar.withMutation(of: self, keyPath: \.fetch) {
            storedFetch = ended
        }
    }

    /// Takes one application.
    private func applied(_ application: QueryApplication<ThreadListOutput>) {
        let next: ThreadListContent =
            switch (application, storedThreads) {
            case (.output(let output, _), _): .loaded(output)
            case (.failure(let failure), .loaded(let output)), (.failure(let failure), .failedKeeping(let output, _)):
                .failedKeeping(output, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedThreads = next
        }
        if case .loaded(let output) = next {
            fetchMissingRoots(of: output.items)
        }
    }

    /// Asks the loader for every missing root still to be fetched, unless this model's request for it has not
    /// answered (DC 8.8); the root arrives as a commit, so only the bookkeeping waits here.
    private func fetchMissingRoots(of items: [ThreadListItem]) {
        for item in items where !fetching.contains(item.id) {
            guard case .missing(let missing) = item.root, missing.needsFetch else {
                continue
            }
            fetching.insert(item.id)
            let events = events
            let room = room
            let root = item.id
            tasks.spawn { [weak self] in
                _ = await events.fetch(root, in: room)
                self?.fetching.remove(root)
            }
        }
    }
}

/// The thread list's live query.
nonisolated package struct ThreadListDefinition: LiveQueryDefinition {
    /// This device of the account: its user decides authorship, the device the authenticity of decrypted roots.
    package let own: OwnDevice

    /// A definition for `own`'s account.
    package init(own: OwnDevice) {
        self.own = own
    }

    /// The account's own user.
    package var account: UserId {
        own.user
    }

    /// Relations (thread summaries), the timeline, decryptions and redactions of roots, member names, and trust, which
    /// decides a decrypted root's authenticity at read time.
    package var interest: Set<InputKind> {
        [.relations, .timeline, .decryption, .redactions, .summary, .trust]
    }

    /// Changes inside the room concern it, and a trust change wherever it is marked.
    package func touches(_ changes: DirtySet, parameters: ThreadListParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: [.relations, .timeline, .decryption, .redactions, .summary], room: parameters.room)
            || ChangeMatch.touches(changes, kinds: [.trust])
    }

    /// The roots most recently active first, each with its root event as a quote reads it, or where the root's fetch
    /// stands when the store lacks it (C89).
    package func read(_ parameters: ThreadListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadListPage {
        guard case .interned(let nid) = try snapshot.lookup(parameters.room) else {
            return ThreadListPage(roots: [], serverNotices: .untagged)
        }
        let limit = try parameters.rows.limit()
        var names = SenderNames()
        var roots: [ThreadRoot] = []
        for row in try snapshot.query(ThreadRootsQuery.ofRoom, FabricStore.Parameters(nid.value, Int64(limit.value))) {
            let root = row.root
            guard case .summary(let summary) = try RelationsRead.threadSummary(of: root, in: snapshot) else {
                continue
            }
            let read = try SourceEventReader(room: parameters.room, own: own, names: names).referenced(root, in: snapshot)
            names = read.names
            roots.append(ThreadRoot(id: root, root: read.source, summary: summary))
        }
        return ThreadListPage(roots: roots, serverNotices: try ServerNoticeRoom.of(nid, in: snapshot))
    }

    /// The items and their diff.
    package func build(_ page: ThreadListPage, parameters: ThreadListParameters, prior: Prior<ThreadListOutput>) -> ThreadListOutput {
        let classifier = EventClassifier(account: account, thread: .main, serverNotices: page.serverNotices, formatter: parameters.formatter)
        let items = page.roots.map { root -> ThreadListItem in
            ThreadListItem(
                id: root.id, root: classifier.referenced(root.root), replies: root.summary.replies, participation: root.summary.participation,
                latest: root.summary.latest)
        }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        return ThreadListOutput(items: items, diff: diff)
    }
}

/// What the thread list shows: a room and how many threads.
nonisolated package struct ThreadListParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// How many threads to read.
    package let rows: PageRows
    /// The formatter of times.
    package let formatter: TimeFormatter
}

/// One snapshot's threads.
nonisolated package struct ThreadListPage: Sendable {
    /// The roots, most recently active first.
    package let roots: [ThreadRoot]
    /// Whether the room is the server-notices room, read in the same snapshot as the roots (DC 9.9).
    package let serverNotices: ServerNoticeRoom
}

/// One root with its summary.
nonisolated package struct ThreadRoot: Sendable {
    /// The root's ID.
    package let id: EventId
    /// What the snapshot holds of the root.
    package let root: ReferencedSource
    /// Its thread summary.
    package let summary: ThreadSummary
}

/// One thread as the list shows it.
nonisolated package struct ThreadListItem: Sendable, Identifiable, Equatable {
    /// The root event.
    package let id: EventId
    /// The root as a timeline row would show it, or the placeholder of its fetch.
    package let root: ReferencedEvent
    /// The reply count to show.
    package let replies: ThreadReplyCount
    /// Whether the user took part.
    package let participation: Participation
    /// The newest reply.
    package let latest: EventId
}

/// What the thread list's builder produces.
nonisolated package struct ThreadListOutput: Sendable {
    /// The threads.
    package let items: [ThreadListItem]
    /// The change from the threads shown before.
    package let diff: ListDiff
}

/// The thread roots of a room, most recently active first (`thread_summary_room`), stored or not.
nonisolated enum ThreadRootsQuery: StoreQuery {
    /// One room's roots.
    case ofRoom

    /// The room integer and the limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// One root.
    typealias Row = ThreadRootRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id
        FROM thread_summary AS s
        JOIN event_ref AS er ON er.event_nid = s.root_nid
        WHERE s.room_nid = ?1
        ORDER BY s.activity_commit DESC
        LIMIT ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs at every thread-list update.
    var heat: StatementHeat { .hot }
}

/// One root of the thread list's read.
nonisolated struct ThreadRootRow: SQLRowDecodable, Sendable {
    /// The root event.
    let root: EventId

    /// Decodes `event_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let root = try? EventId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.root = root
    }
}

/// How a thread list's fetch of the server's threads stands.
package enum ThreadFetch: Sendable, Equatable {
    /// Requests are being made (or the fetch was cancelled with the model before it ended).
    case fetching
    /// It ended after `pages` stored pages: a page of rows was fetched, or the server had no further page.
    case complete(pages: Int)
    /// A request ended without a page (another process owns the account, or it failed); the store's threads stay
    /// shown.
    case stopped(ThreadHistoryResult)
}

/// What the thread list shows.
package enum ThreadListContent {
    /// The first read has not finished.
    case loading
    /// The threads.
    case loaded(ThreadListOutput)
    /// The last read failed; the threads before stay shown.
    case failedKeeping(ThreadListOutput, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)
}
