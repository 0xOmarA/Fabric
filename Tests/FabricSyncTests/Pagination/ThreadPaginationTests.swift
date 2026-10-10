import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The pagination controller's thread demands (DC 7.4, 8.5 "Filling", "Thread list"): a thread view's gap is filled
/// through `GET /relations/{root}/m.thread` with the gap's newer side as `from` and its older side as `to`, the replies
/// placed oldest first before the gap's newer side, the gap moved to the page's `next_batch` or closed where the page
/// reaches a reply already placed on its older side; the thread list stores `/threads` pages. The scripted server is the
/// weaker oracle here; `ThreadFillIntegrationTests` checks the fill against tuwunel with replies nio sent.
///
/// Every test's thread has root `e21` and two live appends: reply `e22` in a batch ending at `s1` (the thread was new,
/// so a gap with no older side precedes it), and reply `e30` in a batch ending at `s2` after the room's live end gained
/// a gap, so a second gap from `s2` back to `s1` precedes it. The thread order is `[gap, e22, gap, e30]`; the replies
/// `e23` to `e29` are stored in the room but not yet in the thread.
@Suite(.serialized, .scratchDirectory)
struct ThreadPaginationTests {
    /// A page with a `next_batch` places its unknown replies oldest first between the gap and the reply after it, leaves
    /// the gap open with the page's `next_batch` as its newer side and its older side unchanged, and the request carried
    /// the gap's tokens; the demand stops once its target of replies is reached.
    @Test func pageWithNextBatchPlacesRepliesOldestFirstAndMovesTheGapsNewerSide() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "tn")
        await thread.fixture.server.script(.relations, .body(["chunk": thread.events([30, 29, 28]), "next_batch": "r1"]))

        // Act
        let result = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: try VisibleItemTarget(2)))
        let order = try await thread.order()
        let tokens = try await thread.tokens(of: thread.newerGap)
        let requests = await thread.fixture.server.requests(.relations)

        // Assert
        #expect(PageSummary.of(result) == PageSummary(requests: 1, placed: 2, visible: 2, stop: .targetReached))
        #expect(order == [thread.olderGapItem, thread.id(22), thread.newerGapItem, thread.id(28), thread.id(29), thread.id(30)])
        #expect(tokens == ThreadGapTokens(from: "r1", to: "s1"))
        #expect(requests.map { ThreadRequest($0.target) } == [ThreadRequest(root: thread.id(21), from: "s2", to: "s1")])
    }

    /// The next page starts at the moved newer side; it reaches `e22`, a reply placed on the gap's older side, so the
    /// replies newer than it are placed and the gap closes, though the page still names a `next_batch`.
    @Test func pageReachingAReplyOnTheOlderSideClosesTheGap() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "tc")
        await thread.fixture.server.script(.relations, .body(["chunk": thread.events([30, 29, 28]), "next_batch": "r1"]))
        await thread.fixture.server.script(.relations, .body(["chunk": thread.events([27, 26, 25, 24, 23, 22, 21]), "next_batch": "r2"]))

        // Act
        let result = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: try VisibleItemTarget(30)))
        let order = try await thread.order()
        let tokens = try await thread.tokens(of: thread.newerGap)
        let requests = await thread.fixture.server.requests(.relations)

        // Assert
        #expect(PageSummary.of(result) == PageSummary(requests: 2, placed: 7, visible: 7, stop: .gapClosed))
        #expect(order == [thread.olderGapItem] + (22...30).map { thread.id($0) })
        #expect(tokens == nil)
        #expect(
            requests.map { ThreadRequest($0.target) } == [
                ThreadRequest(root: thread.id(21), from: "s2", to: "s1"), ThreadRequest(root: thread.id(21), from: "r1", to: "s1"),
            ])
    }

    /// A page without `next_batch` reached the thread's first reply or the bound: its replies older than `e22` are
    /// placed before it, oldest first, and the gap closes; the older gap, which has no older side, is asked without `to`.
    @Test func pageWithoutNextBatchClosesAGapWithNoOlderSide() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "to")
        await thread.fixture.server.script(.relations, .body(["chunk": thread.events([22, 15, 12])]))

        // Act
        let result = await thread.fixture.controller.paginate(.threadGap(thread.olderGap, targetReplies: try VisibleItemTarget(30)))
        let order = try await thread.order()
        let requests = await thread.fixture.server.requests(.relations)

        // Assert
        #expect(PageSummary.of(result) == PageSummary(requests: 1, placed: 2, visible: 2, stop: .gapClosed))
        #expect(order == [thread.id(12), thread.id(15), thread.id(22), thread.newerGapItem, thread.id(30)])
        #expect(requests.map { ThreadRequest($0.target) } == [ThreadRequest(root: thread.id(21), from: "s1", to: nil)])
    }

    /// DC 7.4 "Progress required": an empty page whose `next_batch` is the gap's own newer side changes nothing, and a
    /// demand right after it waits for the gap's retry instant instead of asking again; once the instant passed, it asks.
    @Test func emptyPageRepeatingTheNewerSideIsNoProgressAndWaitsForItsRetry() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "tp")
        await thread.fixture.server.script(.relations, .body(["chunk": [], "next_batch": "s2"]))
        await thread.fixture.server.script(.relations, .body(["chunk": thread.events([30, 29]), "next_batch": "r1"]))
        let target = try VisibleItemTarget(1)
        let first = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: target))

        // Act
        let waiting = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: target))
        let requestsWhileWaiting = await thread.fixture.server.requests(.relations).count
        thread.fixture.clock.advance(by: .seconds(3_600))
        let retried = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: target))

        // Assert
        #expect(PageSummary.of(first) == PageSummary(requests: 1, placed: 0, visible: 0, stop: .noProgress))
        #expect(waiting == .threadFailing(thread.newerGap, .serverTransient))
        #expect(requestsWhileWaiting == 1)
        #expect(PageSummary.of(retried) == PageSummary(requests: 1, placed: 1, visible: 1, stop: .targetReached))
        #expect(try await thread.tokens(of: thread.newerGap) == ThreadGapTokens(from: "r1", to: "s1"))
    }

    /// A failed `/relations` request leaves the gap as it was and answers `threadFailing`; a demand before the retry
    /// instant sends nothing.
    @Test func failedRequestIsThreadFailingAndNotRepeatedBeforeItsRetryInstant() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "tf")
        await thread.fixture.server.script(.relations, .failure(.serverUnavailable(status: 503)))
        let target = try VisibleItemTarget(5)

        // Act
        let failed = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: target))
        let again = await thread.fixture.controller.paginate(.threadGap(thread.newerGap, targetReplies: target))
        let requests = await thread.fixture.server.requests(.relations).count

        // Assert
        #expect(failed == .threadFailing(thread.newerGap, .serverTransient))
        #expect(again == .threadFailing(thread.newerGap, .serverTransient))
        #expect(requests == 1)
        #expect(try await thread.tokens(of: thread.newerGap) == ThreadGapTokens(from: "s2", to: "s1"))
    }

    /// One request per thread gap: a second demand for a gap whose page is in flight waits for that page's result.
    @Test func secondDemandForAThreadGapInFlightSharesItsRequest() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "ts")
        let controller = thread.fixture.controller
        let gap = thread.newerGap
        let target = try VisibleItemTarget(1)
        await thread.fixture.server.script(.relations, .body(["chunk": thread.events([30, 29]), "next_batch": "r1"]))
        await thread.fixture.server.hold(.relations)
        let first = Task { await controller.paginate(.threadGap(gap, targetReplies: target)) }
        try await waitUntil { await thread.fixture.server.waiting(.relations) == 1 }
        let second = Task { await controller.paginate(.threadGap(gap, targetReplies: target)) }
        try await waitUntil { await controller.waitingThreadDemands(of: gap) == 1 }

        // Act
        await thread.fixture.server.release(.relations)
        let results = [await first.value, await second.value]
        let requests = await thread.fixture.server.requests(.relations).count

        // Assert
        let page = PageSummary(requests: 1, placed: 1, visible: 1, stop: .targetReached)
        #expect(results.map(PageSummary.of) == [page, page])
        #expect(requests == 1)
    }

    /// A gap that no longer exists has nothing to fill and sends no request.
    @Test func goneThreadGapHasNothingToFill() async throws {
        // Arrange
        let thread = try await ScriptedThread.make(tag: "tg")
        let gone = try ThreadGapID(thread.newerGap.value + 100)

        // Act
        let result = await thread.fixture.controller.paginate(.threadGap(gone, targetReplies: try VisibleItemTarget(5)))
        let requests = await thread.fixture.server.requests(.relations).count

        // Assert
        #expect(result == .nothingToFill)
        #expect(requests == 0)
    }

    /// DC 8.5 "Thread list": the first page is asked without `from` and the next with the first page's `next_batch`;
    /// each answers its roots in the server's order, stored, with the token of the page after it.
    @Test func threadListPagesAreAskedInTurnAndTheirRootsStored() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "tl", head: 11))
        try await fixture.createRoom()
        let room = fixture.room
        await fixture.server.script(.threads, .body(["chunk": [fixture.server.eventJSON(7, of: room), fixture.server.eventJSON(4, of: room)], "next_batch": "n1"]))
        await fixture.server.script(.threads, .body(["chunk": [fixture.server.eventJSON(2, of: room)]]))

        // Act
        let first = await fixture.controller.paginate(.threadList(room.room, from: nil))
        let second = await fixture.controller.paginate(.threadList(room.room, from: try PaginationToken("n1")))
        let ids = try [7, 4, 2].map { try room.eventID($0).rawValue }
        let stored = try await fixture.read { snapshot throws(StoreFailure) in
            var stored: [Int64] = []
            for id in ids {
                stored.append(try snapshot.query(StoredEventProbe.byID, id).first ?? 0)
            }
            return stored
        }
        let requests = await fixture.server.requests(.threads).map { ThreadListRequest($0.target) }

        // Assert
        #expect(first == .threadListed(ThreadListPage(roots: [try room.eventID(7), try room.eventID(4)], next: try PaginationToken("n1"))))
        #expect(second == .threadListed(ThreadListPage(roots: [try room.eventID(2)], next: nil)))
        #expect(stored == [1, 1, 1])
        #expect(requests == [ThreadListRequest(from: nil, include: "all"), ThreadListRequest(from: "n1", include: "all")])
    }

    /// A failed thread list request answers `threadListFailing` with its class.
    @Test func failedThreadListRequestIsThreadListFailing() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "tx", head: 11))
        try await fixture.createRoom()
        await fixture.server.script(.threads, .failure(.serverUnavailable(status: 502)))

        // Act
        let result = await fixture.controller.paginate(.threadList(fixture.room.room, from: nil))

        // Assert
        #expect(result == .threadListFailing(fixture.room.room, .serverTransient))
    }
}

/// A scripted room with the thread every test starts from.
private struct ScriptedThread {
    /// The store, server and controller.
    let fixture: PaginationFixture
    /// The gap before `e22`, with no older side.
    let olderGap: ThreadGapID
    /// The gap before `e30`, from `s2` back to `s1`.
    let newerGap: ThreadGapID

    /// The thread of room `tag`.
    static func make(tag: String) async throws -> ScriptedThread {
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: tag, head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let room = fixture.room
        let root = try room.eventID(21)
        let first = ThreadLiveReply(event: try room.eventID(22), root: root)
        let second = ThreadLiveReply(event: try room.eventID(30), root: root)
        let firstBatch = try SyncToken("s1")
        let secondBatch = try SyncToken("s2")
        try await fixture.write { txn throws(StoreFailure) in
            try ThreadOrder.appendLive([first], batch: ThreadLiveBatch(room: room.room, nextBatch: firstBatch, liveGapSequence: 0), in: &txn)
            try ThreadOrder.appendLive([second], batch: ThreadLiveBatch(room: room.room, nextBatch: secondBatch, liveGapSequence: 1), in: &txn)
        }
        let gaps = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapRows.all, NoBindings()) }
        guard gaps.count == 2 else {
            throw ThreadSetupFailure.gaps(gaps.count)
        }
        return ScriptedThread(fixture: fixture, olderGap: try ThreadGapID(gaps[0]), newerGap: try ThreadGapID(gaps[1]))
    }

    /// The ID of event `index`.
    func id(_ index: Int) -> String {
        "$\(fixture.room.tag)e\(index)"
    }

    /// The older gap as `order()` shows it.
    var olderGapItem: String {
        "gap:\(olderGap.value)"
    }

    /// The newer gap as `order()` shows it.
    var newerGapItem: String {
        "gap:\(newerGap.value)"
    }

    /// The JSON of events `indexes`, in the given order.
    func events(_ indexes: [Int]) -> JSONValue {
        .array(indexes.map { fixture.server.eventJSON($0, of: fixture.room) })
    }

    /// The thread's items in order: event IDs and `gap:<id>`.
    func order() async throws -> [String] {
        let root = id(21)
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadItemsProbe.ofRoot, root) }
    }

    /// The tokens of `gap`, `nil` when it no longer exists.
    func tokens(of gap: ThreadGapID) async throws -> ThreadGapTokens? {
        try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapTokensProbe.byID, gap.value).first }
    }
}

/// What a demand's pages did, without the merge reports a thread fill never has.
private struct PageSummary: Sendable, Equatable {
    /// Requests sent.
    let requests: Int
    /// Replies placed.
    let placed: Int
    /// Rows that render.
    let visible: Int
    /// Why the demand stopped.
    let stop: PaginationStop

    /// The summary of a `paged` result, `nil` for any other.
    static func of(_ result: PaginationResult) -> PageSummary? {
        guard case .paged(let report) = result, report.reports.isEmpty else {
            return nil
        }
        return PageSummary(requests: report.requests, placed: report.placed, visible: report.visible, stop: report.stop)
    }
}

/// Why the thread could not be set up.
private enum ThreadSetupFailure: Error {
    /// The live appends left this many gaps instead of two.
    case gaps(Int)
}

/// A thread gap's tokens.
private struct ThreadGapTokens: Sendable, Equatable, SQLRowDecodable {
    /// `from_token`.
    let from: String
    /// `to_token`.
    let to: String?

    /// Tokens from their values.
    init(from: String, to: String?) {
        self.from = from
        self.to = to
    }

    /// Decodes `from_token, to_token`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        from = try row.text(0)
        to = try row.optionalText(1)
    }
}

/// A logged `/relations` request: the root in its path and the query's `from`, `to`, `dir` and `limit`.
private struct ThreadRequest: Sendable, Equatable {
    /// The path's event ID.
    let root: String
    /// `from`.
    let from: String?
    /// `to`.
    let to: String?
    /// `dir`.
    let dir: String?
    /// `limit`.
    let limit: String?
    /// The path's relation type.
    let relType: String

    /// The request the controller should send: backward, 50 replies, `m.thread`.
    init(root: String, from: String, to: String?) {
        self.root = root
        self.from = from
        self.to = to
        dir = "b"
        limit = "50"
        relType = "m.thread"
    }

    /// The request a logged target names.
    init(_ target: String) {
        let components = URLComponents(string: target)
        let segments = (components?.percentEncodedPath ?? "").split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        let index = segments.firstIndex(of: "relations") ?? segments.endIndex
        root = segments.indices.contains(index + 1) ? segments[index + 1] : ""
        relType = segments.indices.contains(index + 2) ? segments[index + 2] : ""
        let items = components?.queryItems ?? []
        from = items.first { $0.name == "from" }?.value
        to = items.first { $0.name == "to" }?.value
        dir = items.first { $0.name == "dir" }?.value
        limit = items.first { $0.name == "limit" }?.value
    }
}

/// A logged `/threads` request's `from` and `include`.
private struct ThreadListRequest: Sendable, Equatable {
    /// `from`.
    let from: String?
    /// `include`.
    let include: String?

    /// A request from its values.
    init(from: String?, include: String?) {
        self.from = from
        self.include = include
    }

    /// The request a logged target names.
    init(_ target: String) {
        let items = URLComponents(string: target)?.queryItems ?? []
        from = items.first { $0.name == "from" }?.value
        include = items.first { $0.name == "include" }?.value
    }
}

/// Every thread gap's rowid, oldest first.
private enum ThreadGapRows: StoreQuery {
    /// Every gap.
    case all

    /// Nothing.
    typealias Bindings = NoBindings
    /// One rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT gap_id FROM thread_gap ORDER BY gap_id" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread gap's tokens.
private enum ThreadGapTokensProbe: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The tokens.
    typealias Row = ThreadGapTokens

    /// The SQL.
    var sql: StaticString { "SELECT from_token, to_token FROM thread_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's items in order.
private enum ThreadItemsProbe: StoreQuery {
    /// By the root's event ID.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// The event ID, or `gap:<id>`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT COALESCE(er.event_id, 'gap:' || t.gap_id) FROM thread_item AS t
        LEFT JOIN event_ref AS er ON er.event_nid = t.event_nid
        WHERE t.root_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)
        ORDER BY t.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether an event is stored: 1 when its `event` row exists.
private enum StoredEventProbe: StoreQuery {
    /// By event ID.
    case byID

    /// The event ID.
    typealias Bindings = String
    /// 1.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM event AS e JOIN event_ref AS er ON er.event_nid = e.event_nid WHERE er.event_id = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}
