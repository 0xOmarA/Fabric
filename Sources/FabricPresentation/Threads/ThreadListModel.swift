package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation

/// The threads of a room (ES 1.8.2 inspector "threads"; DC 8.5): each root with its reply count and whether the user
/// took part, most recently active first, rebuilt from DC's thread summaries through the per-frame pipeline. Opening
/// one shows its timeline (`TimelineModel` with `.thread(root:)`).
///
/// The store knows only the threads whose replies reached it, so the list also asks the server's thread list
/// (`/threads`, DC 8.5 "Thread list") through the account's pagination controller: the first page when the list opens,
/// the next ones when the view nears the end (`loadMore()`). The roots and their bundled latest replies it stores feed
/// the thread summaries, so they appear through the same live query, ordered by activity, never by timestamps.
///
/// ```swift
/// let threads = ThreadListModel(room: room, account: me, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter, pagination: pagination)
/// threads.loadMore()   // the table showed one of its last rows
/// ```
package final class ThreadListModel: Observable {
    /// The threads a page holds.
    package static let pageRows = 100

    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<ThreadListDefinition>
    /// Where the server's thread list is asked for.
    private let pagination: any PaginationRequesting
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The thread list requests.
    private let tasks = ModelTasks()
    /// The threads shown.
    private var storedThreads: ThreadListContent = .loading
    /// Where the server's thread list stands.
    private var storedServerList: ThreadListFetch = .loading(from: nil)

    /// The threads of `room`; asks `pagination` for the server's first page of threads at once.
    package init(
        room: RoomId, account: UserId, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling, formatter: TimeFormatter,
        pagination: any PaginationRequesting
    ) {
        self.room = room
        self.pagination = pagination
        query = LiveQuery(
            definition: ThreadListDefinition(account: account),
            parameters: ThreadListParameters(room: room, rows: PageRows(clamping: Self.pageRows), formatter: formatter), reader: reader,
            feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
        request(from: nil)
    }

    /// The threads shown.
    package var content: ThreadListContent {
        registrar.access(self, keyPath: \.content)
        return storedThreads
    }

    /// Where the server's thread list stands.
    package var serverList: ThreadListFetch {
        registrar.access(self, keyPath: \.serverList)
        return storedServerList
    }

    /// The tasks the model owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count
    }

    /// The view nears the end of the list: asks for the server's next page of threads, or again for a page whose
    /// request failed; does nothing while a request is in flight or after the last page.
    package func loadMore() {
        switch storedServerList {
        case .waiting(let from), .failed(let from, _): request(from: from)
        case .loading, .complete: return
        }
    }

    /// Asks for the thread list page after `from` (the newest page when absent).
    private func request(from: PaginationToken?) {
        setServerList(.loading(from: from))
        let pagination = pagination
        let room = room
        tasks.spawn { [weak self] in
            let result = await pagination.paginate(.threadList(room, from: from))
            self?.setServerList(ThreadListFetch.after(result, from: from))
        }
    }

    /// Replaces the server list's state.
    private func setServerList(_ fetch: ThreadListFetch) {
        registrar.withMutation(of: self, keyPath: \.serverList) {
            storedServerList = fetch
        }
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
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
    }
}

/// The thread list's live query.
nonisolated package struct ThreadListDefinition: LiveQueryDefinition {
    /// The account's own user.
    package let account: UserId

    /// A definition for `account`.
    package init(account: UserId) {
        self.account = account
    }

    /// Relations (thread summaries), the timeline, decryptions and redactions of roots, and member names.
    package var interest: Set<InputKind> {
        [.relations, .timeline, .decryption, .redactions, .summary]
    }

    /// Changes inside the room concern it.
    package func touches(_ changes: DirtySet, parameters: ThreadListParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest, room: parameters.room)
    }

    /// The roots most recently active first, each with its root event as the timeline reads it.
    package func read(_ parameters: ThreadListParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadListPage {
        guard case .interned(let nid) = try snapshot.lookup(parameters.room) else {
            return ThreadListPage(roots: [])
        }
        let limit = try parameters.rows.limit()
        var names = SenderNames()
        var roots: [ThreadRoot] = []
        for row in try snapshot.query(ThreadRootsQuery.ofRoom, FabricStore.Parameters(nid.value, Int64(limit.value))) {
            guard case .summary(let summary) = try RelationsRead.threadSummary(of: row.root, in: snapshot),
                case .interned(let reference) = try snapshot.lookup(row.root),
                let envelope = try snapshot.query(EventEnvelopeQuery.byNid, reference.nid.value).first,
                let sender = row.sender, let timestamp = row.timestamp
            else {
                continue
            }
            let columns = EventColumns(
                id: row.root, sender: sender, type: envelope.type, timestamp: timestamp, decode: envelope.decode,
                redaction: envelope.redaction, raw: envelope.raw)
            let read = try SourceEventReader(room: parameters.room, names: names).read(columns, nid: reference.nid, in: snapshot)
            names = read.names
            roots.append(ThreadRoot(event: read.event, summary: summary))
        }
        return ThreadListPage(roots: roots)
    }

    /// The items and their diff.
    package func build(_ page: ThreadListPage, parameters: ThreadListParameters, prior: Prior<ThreadListOutput>) -> ThreadListOutput {
        let classifier = EventClassifier(account: account, thread: .main, formatter: parameters.formatter)
        let items = page.roots.map { root -> ThreadListItem in
            let content: ThreadRootContent =
                switch classifier.classify(root.event) {
                case .visible(let content): .shown(content)
                case .membership(let change): .shown(.stateChange(change))
                case .hidden: .notShown
                }
            return ThreadListItem(
                id: root.event.id, root: content, replies: root.summary.replies, participation: root.summary.participation,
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
}

/// One root with its summary.
nonisolated package struct ThreadRoot: Sendable {
    /// The root event.
    package let event: SourceEvent
    /// Its thread summary.
    package let summary: ThreadSummary
}

/// One thread as the list shows it.
nonisolated package struct ThreadListItem: Sendable, Identifiable, Equatable {
    /// The root event.
    package let id: EventId
    /// The root as a timeline row would show it.
    package let root: ThreadRootContent
    /// The reply count to show.
    package let replies: ThreadReplyCount
    /// Whether the user took part.
    package let participation: Participation
    /// The newest reply.
    package let latest: EventId
}

/// How a thread's root shows.
nonisolated package enum ThreadRootContent: Sendable, Equatable {
    /// As this timeline item.
    case shown(TimelineItemContent)
    /// The root is not a displayable event (redacted state, unknown type).
    case notShown
}

/// What the thread list's builder produces.
nonisolated package struct ThreadListOutput: Sendable {
    /// The threads.
    package let items: [ThreadListItem]
    /// The change from the threads shown before.
    package let diff: ListDiff
}

/// The thread roots of a room, most recently active first (`thread_summary_room`), with each root's sender and time
/// when the root event is stored.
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
        SELECT er.event_id, e.origin_ts, ur.user_id
        FROM thread_summary AS s
        JOIN event_ref AS er ON er.event_nid = s.root_nid
        LEFT JOIN event AS e ON e.event_nid = s.root_nid
        LEFT JOIN user_ref AS ur ON ur.user_nid = e.sender_nid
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
    /// Its timestamp, when the root event is stored.
    let timestamp: ServerInstant?
    /// Its sender, when the root event is stored.
    let sender: UserId?

    /// Decodes `event_id, origin_ts, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        guard let root = try? EventId(text) else {
            throw row.failure(0, .outOfRange)
        }
        self.root = root
        timestamp = try row.optionalInt64(1).map { ServerInstant(milliseconds: $0) }
        sender = try row.optionalText(2).flatMap { try? UserId($0) }
    }
}

/// Where a thread list's requests for the server's threads stand (DC 8.5 "Thread list").
nonisolated package enum ThreadListFetch: Sendable, Equatable {
    /// The page after `from` (the newest page when absent) is being asked for.
    case loading(from: PaginationToken?)
    /// The page after `from` is next, asked for when the view nears the end.
    case waiting(from: PaginationToken?)
    /// The server's last page was stored.
    case complete
    /// The request for the page after `from` failed with this class; the view's next `loadMore()` asks again.
    case failed(from: PaginationToken?, FailureClass)

    /// The state after the request for the page after `from` ended with `result`.
    static func after(_ result: PaginationResult, from: PaginationToken?) -> ThreadListFetch {
        switch result {
        case .threadListed(let page): page.next.map { .waiting(from: $0) } ?? .complete
        case .threadListFailing(_, let failure): .failed(from: from, failure)
        case .storeFailed: .failed(from: from, .storageTransient)
        case .paged, .nothingToFill, .unavailable, .failing, .focused, .threadFailing: .waiting(from: from)
        }
    }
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
