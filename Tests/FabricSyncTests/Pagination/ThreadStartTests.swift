import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A thread's first open and the fill's request form (DC 8.5 "First open", "Filling"; `threading.md`: clients get a
/// thread's events from `GET /relations/{threadRootId}`; `_index.md`: `rel_type=m.thread` would filter out the relations
/// to the thread's events). A thread the store has no order of is seeded at its first open with one gap from the stored
/// sync position, and the fill asks `/relations/{root}` without a relation type and with `recurse`, storing every event
/// it returns and placing only the thread's replies. The scripted server is the weaker oracle;
/// `ThreadStartIntegrationTests` opens threads nio made against tuwunel.
///
/// Every room's main holds its ten newest messages, `e21` (the thread's root) to `e30`, and the stored sync position is
/// `s-live`.
@Suite(.scratchDirectory)
struct ThreadStartTests {
    /// The root and its latest reply came only through the thread list, so the thread has no order: the open demand
    /// seeds it and sends one `/relations` backward from the live position with no `to`, places the replies oldest
    /// first, and closes the gap because the page names no `next_batch`.
    @Test func threadWithNoStoredOrderIsSeededAndFilledOnOpen() async throws {
        // Arrange
        let thread = try await StartedThread.make(tag: "sa")
        await thread.fixture.server.script(.threads, .body(["chunk": [thread.rootWithBundle(latest: 3)]]))
        _ = try await thread.listThreads()
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(3), thread.reply(2), thread.reply(1)]]))

        // Act
        let result = await thread.fixture.controller.paginate(.threadStart(thread.room, root: thread.root, targetReplies: try VisibleItemTarget(30)))
        let requests = await thread.fixture.server.requests(.relations)
        let order = try await thread.order()
        let gaps = try await thread.gapCount()

        // Assert
        #expect(StartedThread.placed(result) == 3)
        #expect(requests.map(StartedThread.relationsQuery) == [RelationsAsked(root: thread.root.rawValue, from: "s-live", to: nil)])
        #expect(order == [try thread.replyID(1), try thread.replyID(2), try thread.replyID(3)].map(\.rawValue))
        #expect(gaps == 0)
    }

    /// The fill's request names the root and no relation type, and asks for relations of relations (`recurse=true`).
    @Test func threadFillOmitsRelTypeAndAsksRecurse() async throws {
        // Arrange
        let thread = try await StartedThread.make(tag: "sr")
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(1)]]))

        // Act
        _ = await thread.fixture.controller.paginate(.threadStart(thread.room, root: thread.root, targetReplies: try VisibleItemTarget(30)))
        let requests = await thread.fixture.server.requests(.relations)

        // Assert
        #expect(requests.map(StartedThread.pathAfterRelations) == [[thread.root.rawValue]])
        #expect(requests.map { StartedThread.query(of: $0)["recurse"] } == ["true"])
    }

    /// A live reply placed the thread's order first: the open demand finds the order, seeds nothing, sends nothing, and
    /// the thread keeps its one gap with the live reply after it.
    @Test func seedAfterALiveAppendCommittedFirstLeavesOneGap() async throws {
        // Arrange
        let thread = try await StartedThread.make(tag: "sl")
        try await thread.storeLiveReply(5, nextBatch: "s-live", liveGapSequence: try await thread.liveGapSequence())

        // Act
        let result = await thread.fixture.controller.paginate(.threadStart(thread.room, root: thread.root, targetReplies: try VisibleItemTarget(30)))
        let requests = await thread.fixture.server.requests(.relations).count
        let order = try await thread.order()

        // Assert
        #expect(result == .nothingToFill)
        #expect(requests == 0)
        #expect(order.count == 2)
        #expect(order.first?.hasPrefix("gap:") == true)
        #expect(order.last == (try thread.replyID(5)).rawValue)
    }

    /// The seed writes the thread state a live append compares: once the seeded gap is filled and closed, a reply of the
    /// next batch, with the room's live end unchanged, continues right after the filled replies with no gap between.
    @Test func liveReplyAfterTheSeededThreadContinuesWithoutAGap() async throws {
        // Arrange
        let thread = try await StartedThread.make(tag: "sn")
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(1)]]))
        _ = await thread.fixture.controller.paginate(.threadStart(thread.room, root: thread.root, targetReplies: try VisibleItemTarget(30)))
        let liveGapSequence = try await thread.liveGapSequence()

        // Act
        try await thread.storeLiveReply(6, nextBatch: "s-next", liveGapSequence: liveGapSequence)
        let order = try await thread.order()
        let gaps = try await thread.gapCount()

        // Assert
        #expect(gaps == 0)
        #expect(order == [try thread.replyID(1), try thread.replyID(6)].map(\.rawValue))
    }

    @Test func backgroundHistoryReopensAThreadAfterLimitedSyncWithNoReply() async throws {
        let thread = try await StartedThread.make(tag: "st", relations: true)
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(1)]]))
        let work = ThreadHistoryWork(room: thread.room, root: thread.root)
        _ = await thread.fixture.controller.paginate(.threadHistory(work))
        #expect(try await thread.gapCount() == 0)

        let room = thread.room
        _ = try await thread.fixture.write { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else { return }
            try txn.execute(LimitedThreadHistorySync.bump, nid, effect: .bookkeeping)
        }
        let pending = try await thread.fixture.readers.read { snapshot throws(StoreFailure) in
            try ThreadHistoryWork.pending(in: snapshot)
        }.value
        #expect(pending.contains(work))
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(2), thread.reply(1)]]))
        _ = await thread.fixture.controller.paginate(.threadHistory(work))
        #expect(try await thread.order() == [thread.replyID(1), thread.replyID(2)].map(\.rawValue))
        #expect(try await thread.gapCount() == 0)
        #expect(await thread.fixture.controller.paginate(.threadHistory(work)) == .nothingToFill)
        #expect(await thread.fixture.server.requests(.relations).count == 2)
    }

    @Test func backgroundHistoryResumesFromItsStoredCursorWithAnUnplacedRoot() async throws {
        let thread = try await StartedThread.make(tag: "su", relations: true, rootIndex: 20)
        try await thread.storeLiveReply(3, nextBatch: "s-live", liveGapSequence: try await thread.liveGapSequence())
        let work = ThreadHistoryWork(room: thread.room, root: thread.root)
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(2)], "next_batch": "older-replies"]))
        _ = await thread.fixture.controller.paginate(.threadHistory(work))
        let pending = try await thread.fixture.readers.read { snapshot throws(StoreFailure) in
            try ThreadHistoryWork.pending(in: snapshot)
        }.value
        #expect(pending.contains(work))
        #expect(try await thread.gapCount() == 1)

        await thread.fixture.server.script(.relations, .body(["chunk": [thread.reply(1)]]))
        _ = await thread.fixture.controller.paginate(.threadHistory(work))
        let requests = await thread.fixture.server.requests(.relations)
        #expect(requests.map { StartedThread.query(of: $0)["from"] } == ["s-live", "older-replies"])
        #expect(try await thread.order() == [thread.replyID(1), thread.replyID(2), thread.replyID(3)].map(\.rawValue))
        #expect(try await thread.gapCount() == 0)
    }

    /// A page holds reply `r1`, a reaction to it and a reaction to the root: `r1` is placed in the thread, the reaction to
    /// it counts on its aggregate and is no thread item, and the reaction to the root stays in main.
    @Test func reactionToABackFilledReplyIsCountedAfterTheFill() async throws {
        // Arrange
        let thread = try await StartedThread.make(tag: "sx", relations: true)
        let onReply = try EventId("$sx-reaction-reply")
        let onRoot = try EventId("$sx-reaction-root")
        await thread.fixture.server.script(
            .relations,
            .body(["chunk": [thread.reaction(onRoot, to: thread.root, at: 30), thread.reaction(onReply, to: try thread.replyID(1), at: 20), thread.reply(1)]]))

        // Act
        _ = await thread.fixture.controller.paginate(.threadStart(thread.room, root: thread.root, targetReplies: try VisibleItemTarget(30)))
        let order = try await thread.order()
        let count = try await thread.reactionCount(on: try thread.replyID(1))
        let rootReactionThread = try await thread.assignment(of: onRoot)

        // Assert
        #expect(order == [(try thread.replyID(1)).rawValue])
        #expect(count == 1)
        #expect(rootReactionThread == ThreadAssignmentKind.main.rawValue)
    }

    /// A page holds reply `r1` and an edit of it: the reply is placed and its effective content is the edit, which is no
    /// thread item.
    @Test func editOfABackFilledReplyShowsTheEditedText() async throws {
        // Arrange
        let thread = try await StartedThread.make(tag: "se", relations: true)
        let edit = try EventId("$se-edit")
        await thread.fixture.server.script(.relations, .body(["chunk": [thread.edit(edit, of: try thread.replyID(1)), thread.reply(1)]]))

        // Act
        _ = await thread.fixture.controller.paginate(.threadStart(thread.room, root: thread.root, targetReplies: try VisibleItemTarget(30)))
        let order = try await thread.order()
        let effective = try await thread.effectiveEdit(of: try thread.replyID(1))

        // Assert
        #expect(order == [(try thread.replyID(1)).rawValue])
        #expect(effective == edit.rawValue)
    }
}

private enum LimitedThreadHistorySync: StoreStatement {
    case bump
    typealias Bindings = RoomNid
    var module: SchemaModuleID { .sync }
    var sql: StaticString { "UPDATE room_meta SET live_gap_seq = live_gap_seq + 1 WHERE room_nid = ?1" }
}

/// A scripted room whose main holds `e21` to `e30`, with the sync position stored, and the thread of `e21`.
private struct StartedThread {
    /// The store, server and controller.
    let fixture: PaginationFixture
    /// The root, usually `e21`.
    let root: EventId

    /// The room.
    var room: RoomId {
        fixture.room.room
    }

    /// The thread of room `tag`, with the relations index registered when `relations` says so.
    static func make(tag: String, relations: Bool = false, rootIndex: Int = 21) async throws -> StartedThread {
        let projections: [any Projection] = relations ? [RelationsIndex(ownUser: PaginationFixture.me, plaintext: TestPlaintexts())] : []
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: tag, head: 31), projections: projections)
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        _ = try await fixture.write { txn throws(StoreFailure) in try txn.execute(SyncPositionSeed.streaming, "s-live", effect: .bookkeeping) }
        return StartedThread(fixture: fixture, root: try fixture.room.eventID(rootIndex))
    }

    /// The ID of reply `index`.
    func replyID(_ index: Int) throws -> EventId {
        try EventId("$\(fixture.room.tag)-r\(index)")
    }

    /// Reply `index` in the thread, sent at `index` seconds after the root.
    func reply(_ index: Int) -> JSONValue {
        event(
            (try? replyID(index)) ?? root, type: "m.room.message", at: Int64(index) * 1_000,
            content: ["msgtype": "m.text", "body": .string("reply \(index)"), "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue)]])
    }

    /// A reaction `id` to `target`, sent `seconds` after the root.
    func reaction(_ id: EventId, to target: EventId, at seconds: Int64) -> JSONValue {
        event(id, type: "m.reaction", at: seconds * 1_000, content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target.rawValue), "key": "👍"]])
    }

    /// An edit `id` of `target`.
    func edit(_ id: EventId, of target: EventId) -> JSONValue {
        event(
            id, type: "m.room.message", at: 40_000,
            content: [
                "msgtype": "m.text", "body": "* reply edited", "m.new_content": ["msgtype": "m.text", "body": "reply edited"],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(target.rawValue)],
            ])
    }

    /// The root as the thread list returns it, with reply `latest` bundled as its thread's latest event.
    func rootWithBundle(latest: Int) -> JSONValue {
        let bundle: JSONValue = ["m.relations": ["m.thread": ["latest_event": reply(latest), "count": 3, "current_user_participated": false]]]
        return .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                JSONObject.Member(key: "room_id", value: .string(room.rawValue)),
                JSONObject.Member(key: "sender", value: "@peer:server.example"),
                JSONObject.Member(key: "type", value: "m.room.message"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_000_021)))),
                JSONObject.Member(key: "content", value: ["msgtype": "m.text", "body": "root"]),
                JSONObject.Member(key: "unsigned", value: bundle),
            ]))
    }

    /// An event of the room's peer, sent `offset` milliseconds after the root.
    private func event(_ id: EventId, type: String, at offset: Int64, content: JSONValue) -> JSONValue {
        .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(id.rawValue)),
                JSONObject.Member(key: "room_id", value: .string(room.rawValue)),
                JSONObject.Member(key: "sender", value: "@peer:server.example"),
                JSONObject.Member(key: "type", value: .string(type)),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(1_700_000_000_021 + offset))),
                JSONObject.Member(key: "content", value: content),
            ]))
    }

    /// Lists the room's threads through the controller's loader, as the threads panel does.
    func listThreads() async throws -> ThreadListPage {
        let loader = ThreadLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)
        return try await loader.threadList(of: room, from: nil, trace: .random())
    }

    /// Stores reply `index` as a live sync batch ending at `nextBatch` would, and appends it to the thread's live end.
    func storeLiveReply(_ index: Int, nextBatch: String, liveGapSequence: Int64) async throws {
        let room = self.room
        let received = try ReceivedEvent(json: try JSONDocument.parse(reply(index).encoded()).root)
        let sorted = ReceivedRoomEvents([received], room: room, wireOrder: .oldestFirst, arrival: .pagination)
        let live = ThreadLiveReply(event: try replyID(index), root: root)
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken(nextBatch), liveGapSequence: liveGapSequence)
        let settlement = FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads())
        _ = try await fixture.write { txn throws(StoreFailure) in
            try settlement.storeUnplaced(sorted, members: [], in: &txn)
            try ThreadOrder.appendLive([live], batch: batch, in: &txn)
        }
    }

    /// The room's `room_meta.live_gap_seq`.
    func liveGapSequence() async throws -> Int64 {
        let room = self.room.rawValue
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(LiveGapSequenceProbe.ofRoom, room).first ?? -1 }
    }

    /// The thread's items in order: event IDs and `gap:<id>`.
    func order() async throws -> [String] {
        let root = self.root.rawValue
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StartedThreadItems.ofRoot, root) }
    }

    /// The number of the thread's gaps.
    func gapCount() async throws -> Int64 {
        let root = self.root.rawValue
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StartedThreadGapCount.ofRoot, root).first ?? -1 }
    }

    /// The reaction count on `event`, summed over its keys.
    func reactionCount(on event: EventId) async throws -> Int64 {
        let id = event.rawValue
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ReactionCountProbe.ofTarget, id).first ?? 0 }
    }

    /// The `event_thread.thread` code of `event`, `-1` when it has none.
    func assignment(of event: EventId) async throws -> Int64 {
        let id = event.rawValue
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadAssignmentProbe.ofEvent, id).first ?? -1 }
    }

    /// The ID of the edit `event_effective` applies to `event`, if any.
    func effectiveEdit(of event: EventId) async throws -> String? {
        let id = event.rawValue
        return try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(EffectiveEditProbe.ofEvent, id).first }
    }

    /// The replies a `paged` result placed, `nil` for any other result.
    static func placed(_ result: PaginationResult) -> Int? {
        guard case .paged(let report) = result else {
            return nil
        }
        return report.placed
    }

    /// The query items of a logged request, by name.
    static func query(of request: ScriptedRequest) -> [String: String] {
        let items = URLComponents(string: request.target)?.queryItems ?? []
        return Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The path segments after `relations`.
    static func pathAfterRelations(_ request: ScriptedRequest) -> [String] {
        let path = request.target.split(separator: "?").first.map(String.init) ?? request.target
        let segments = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard let index = segments.firstIndex(of: "relations") else {
            return []
        }
        return Array(segments[(index + 1)...])
    }

    /// What a logged `/relations` request asked for.
    static func relationsQuery(_ request: ScriptedRequest) -> RelationsAsked {
        let query = query(of: request)
        return RelationsAsked(root: pathAfterRelations(request).first ?? "", from: query["from"], to: query["to"])
    }
}

/// What a `/relations` request asked for.
private struct RelationsAsked: Sendable, Equatable {
    /// The root in the path.
    let root: String
    /// `from`.
    let from: String?
    /// `to`.
    let to: String?
}

/// Stores a streaming sync position with a token, as the first sync leaves it.
private enum SyncPositionSeed: StoreStatement {
    /// The row.
    case streaming

    /// The token.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest)
        VALUES (1, 2, ?1, 1, x'ABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABAB')
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's live-gap counter.
private enum LiveGapSequenceProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT m.live_gap_seq FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's items in order.
private enum StartedThreadItems: StoreQuery {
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

/// The number of a thread's gaps.
private enum StartedThreadGapCount: StoreQuery {
    /// By the root's event ID.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM thread_gap WHERE root_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The reaction count on an event, over its keys.
private enum ReactionCountProbe: StoreQuery {
    /// By the target's event ID.
    case ofTarget

    /// The target's event ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT COALESCE(sum(count), 0) FROM reaction_aggregate WHERE target_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// An event's thread assignment code.
private enum ThreadAssignmentProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// `event_thread.thread`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT thread FROM event_thread WHERE event_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The edit applied to an event.
private enum EffectiveEditProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The edit's event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id FROM event_effective AS f JOIN event_ref AS er ON er.event_nid = f.edit_nid
        WHERE f.event_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
