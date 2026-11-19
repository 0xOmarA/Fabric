import FabricCore
import FabricJSON
@testable import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// The move's steps over a real store (`docs/research/search-spec-proposal.md#the-search-engine-contract`), through a stand-in of the search file's writer
/// (`RecordingMoveWriter`), because the writer's planner entry has not landed: which conversations the first
/// transaction lists, the order of the walk, every event written once and newest first, a move that resumes from what
/// the file says, and work per step that does not grow with the conversation.
@Suite(.scratchDirectory)
struct SearchMoveTests {
    /// The lead's condition (a) of 2026-11-17: the first transaction on a new file gives every conversation that holds
    /// events a row, so no conversation with history older than the file can count as moved by having none. A
    /// conversation the store holds only state events of gets one too, which its first batch finds empty and marks
    /// done. Each row starts below one past the snapshot's newest event, with its walk events counted (`to_move`) and
    /// nothing handed over yet. Fails if a count included a state event or missed a message.
    @Test func firstTransactionGivesEveryConversationWithEventsARow() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let withEvents = (0..<5).map { TestIDs.room("move-\($0)") }
        for (index, room) in withEvents.enumerated() {
            try await store.store((0...index).map { TestEvent.text("m\(index)-\($0)", "note \($0)", at: Int64(index * 100 + $0)) }, in: room)
        }
        try await store.setRoom(TestIDs.room("move-named"), own: .joined, name: "Named only")
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)

        // Act
        let first = try await move.step(first: [])
        let rows = try await writer.moveState().conversations
        let newest = try await store.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(MoveNewestEventQuery.newest, NoBindings()).first?.event
        }.value
        await store.close()

        // Assert
        #expect(first == .begun(conversations: withEvents.count + 1))
        #expect(rows[TestIDs.room("move-named")] != nil)
        let missing = withEvents.filter { rows[$0] == nil }.map(\.rawValue)
        #expect(missing == [], "conversations with events older than the file and no row: \(missing)")
        let below = try EventNid(try #require(newest) + 1)
        var expected = [TestIDs.room("move-named"): SearchMoveProgress(below: below, done: false, toMove: 0, moved: 0)]
        for (index, room) in withEvents.enumerated() {
            expected[room] = SearchMoveProgress(below: below, done: false, toMove: index + 1, moved: 0)
        }
        #expect(rows == expected)
    }

    /// Every searchable event of a conversation is handed to the writer once, newest first, in batches of
    /// `batchSize`, the last one saying the walk is done; a state event and another conversation's events are not.
    @Test func everyEventOnceNewestFirstInBatches() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("long")
        let events = (0..<600).map { TestEvent.text("long-\($0)", "line \($0)", at: Int64($0)) }
        try await store.store(events, in: room, perTransaction: 200)
        try await store.store([TestEvent.text("other-0", "elsewhere", at: 5)], in: TestIDs.room("other"))
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)

        // Act
        _ = try await move.step(first: [room])
        var batches: [SearchMoveBatch] = []
        while case .walked(let batch, _) = try await move.step(first: [room]), batch.conversation == room {
            batches.append(batch)
            if batch.done {
                break
            }
        }
        await store.close()

        // Assert
        #expect(batches.map(\.events.count) == [256, 256, 88])
        #expect(batches.map(\.done) == [false, false, true])
        #expect(batches.flatMap(\.events) == events.reversed().map(\.id))
    }

    /// What arrives after the move's first snapshot (S0) is the live path's (`docs/research/search-spec-proposal.md#the-search-engine-contract`):
    /// a conversation's walk hands over exactly the events S0 held, never one stored after the move began, and its
    /// row's `moved` reaches its `to_move` as the walk ends. Fails if the first batch walked from the top (it would take
    /// the later events, and `moved` would pass `to_move`), or if the start's count missed or added an event.
    @Test func theWalkHandsOverWhatTheStartHeldAndMovedReachesToMove() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("bounded")
        let before = (0..<300).map { TestEvent.text("before-\($0)", "line \($0)", at: Int64($0)) }
        try await store.store(before, in: room, perTransaction: 300)
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)
        _ = try await move.step(first: [room])
        let after = (0..<20).map { TestEvent.text("after-\($0)", "late \($0)", at: Int64(1_000 + $0)) }
        try await store.store(after, in: room)

        // Act
        while try await move.step(first: [room]) != .finished {}
        let row = try await writer.moveState().conversations[room]
        await store.close()

        // Assert
        #expect(writer.batches.flatMap(\.events) == before.reversed().map(\.id))
        #expect(row?.toMove == 300)
        #expect(row?.moved == 300)
        #expect(row?.done == true)
    }

    /// A conversation holding messages of several kinds (encrypted and in clear) is walked newest first across the
    /// kinds, every event once, each batch read type by type within the batch's limit.
    @Test func theWalkMergesTheKindsNewestFirst() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("mixed")
        let events = (0..<300).map { $0 % 3 == 0 ? TestEvent.encrypted("mixed-\($0)", at: Int64($0)) : TestEvent.text("mixed-\($0)", "w", at: Int64($0)) }
        try await store.store(events, in: room, perTransaction: 300)
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)

        // Act
        while try await move.step(first: [room]) != .finished {}
        await store.close()

        // Assert
        #expect(writer.batches.map(\.events.count) == [256, 44])
        #expect(writer.batches.flatMap(\.events) == events.reversed().map(\.id))
    }

    /// The conversations the person has open come first, then a conversation already started, then the rest; a
    /// conversation opened while another is walked goes ahead of it at the next step, and the started one continues
    /// after it. Here: b is open (two batches of its 300 events: 256, then 44 and done); then a, first by identifier
    /// among conversations with no opening or activity; then c, opened while a is walked; then a again, the started
    /// one.
    @Test func theOpenConversationFirstThenTheStartedOneThenTheRest() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let rooms = ["a", "b", "c"].map { TestIDs.room("order-\($0)") }
        for (index, room) in rooms.enumerated() {
            let events = (0..<300).map { TestEvent.text("order\(index)-\($0)", "word \($0)", at: Int64($0)) }
            try await store.store(events, in: room, perTransaction: 300)
        }
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)

        // Act
        _ = try await move.step(first: [rooms[1]])
        let first = try await move.step(first: [rooms[1]])
        let second = try await move.step(first: [rooms[1]])
        let third = try await move.step(first: [])
        let fourth = try await move.step(first: [rooms[2]])
        let fifth = try await move.step(first: [])
        await store.close()

        // Assert
        #expect([first, second, third, fourth, fifth].map(Self.conversation(of:)) == [rooms[1], rooms[1], rooms[0], rooms[2], rooms[0]])
    }

    /// A conversation whose walk handed over a batch continues before one not started, whatever their order: here c
    /// (last by identifier) is walked one batch while open, then nothing is open and c goes on before a. Every row has
    /// its start position from the first transaction on, so "started" is a batch handed over, not a position. Fails if
    /// a row counted as started by having a position (a would come first).
    @Test func aStartedConversationContinuesBeforeOneNotStarted() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let rooms = ["a", "c"].map { TestIDs.room("started-\($0)") }
        for (index, room) in rooms.enumerated() {
            try await store.store((0..<300).map { TestEvent.text("started\(index)-\($0)", "word \($0)", at: Int64($0)) }, in: room, perTransaction: 300)
        }
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)

        // Act
        _ = try await move.step(first: [rooms[1]])
        let open = try await move.step(first: [rooms[1]])
        let next = try await move.step(first: [])
        await store.close()

        // Assert
        #expect([open, next].map(Self.conversation(of:)) == [rooms[1], rooms[1]])
    }

    /// The order among conversations nobody has open: the newest opening first, then the newest activity, then the
    /// rest by identifier.
    @Test func theRestByTheirLastOpeningThenTheirLastActivity() {
        // Arrange
        let opened = SearchMove.order(TestIDs.room("opened"), opened: 2_000, active: 10)
        let openedEarlier = SearchMove.order(TestIDs.room("opened-earlier"), opened: 1_000, active: 9_000)
        let active = SearchMove.order(TestIDs.room("active"), opened: nil, active: 5_000)
        let quiet = SearchMove.order(TestIDs.room("quiet"), opened: nil, active: 1)
        let unknownA = SearchMove.order(TestIDs.room("unknown-a"), opened: nil, active: nil)
        let unknownB = SearchMove.order(TestIDs.room("unknown-b"), opened: nil, active: nil)

        // Act
        let sorted = [unknownB, quiet, active, unknownA, openedEarlier, opened].sorted()

        // Assert
        #expect(sorted == [opened, openedEarlier, active, quiet, unknownA, unknownB])
    }

    /// A move that stops between any two steps (a quit, a crash, a handover) and starts again from what the file says
    /// hands the writer the same batches as one that never stopped.
    @Test func aMoveStartedAgainContinuesWhereTheFileSays() async throws {
        // Arrange
        let store = try await SearchStore.make()
        for (index, room) in [TestIDs.room("resume-a"), TestIDs.room("resume-b")].enumerated() {
            try await store.store((0..<400).map { TestEvent.text("r\(index)-\($0)", "word \($0)", at: Int64($0)) }, in: room, perTransaction: 400)
        }
        let straight = RecordingMoveWriter()
        let stopping = RecordingMoveWriter()

        let once = SearchMove(readers: store.readers, writer: straight, me: SearchStore.alice)

        // Act
        while try await once.step(first: []) != .finished {}
        while try await SearchMove(readers: store.readers, writer: stopping, me: SearchStore.alice).step(first: []) != .finished {}
        await store.close()

        // Assert
        #expect(stopping.batches == straight.batches)
        #expect(straight.batches.flatMap(\.events).count == 800)
        #expect(Set(straight.batches.flatMap(\.events)).count == 800)
    }

    /// The work of one batch's read does not grow with the conversation: a batch of a conversation of 3,000 events
    /// runs within a tenth of the statement steps of one of 300 (a read of the whole conversation would run ten times
    /// as many; the index's depth may add a step or two).
    @Test func aBatchsReadCostsTheSameInAShortAndALongConversation() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let short = TestIDs.room("short")
        let long = TestIDs.room("long")
        try await store.store((0..<300).map { TestEvent.text("s-\($0)", "w \($0)", at: Int64($0)) }, in: short, perTransaction: 300)
        try await store.store((0..<3_000).map { TestEvent.text("l-\($0)", "w \($0)", at: Int64($0)) }, in: long, perTransaction: 1_000)

        // Act
        let shortSteps = try await store.read { snapshot throws(StoreFailure) in
            let before = snapshot.statementSteps
            _ = try SearchMove.batch(of: short, below: nil, me: SearchStore.alice, in: snapshot)
            return snapshot.statementSteps - before
        }
        let longSteps = try await store.read { snapshot throws(StoreFailure) in
            let before = snapshot.statementSteps
            _ = try SearchMove.batch(of: long, below: nil, me: SearchStore.alice, in: snapshot)
            return snapshot.statementSteps - before
        }
        await store.close()

        // Assert
        #expect(longSteps * 10 < shortSteps * 11, "\(longSteps) steps at 3,000 events against \(shortSteps) at 300")
    }

    /// The lead's decision of 2026-11-17 12:26 on use facts: the first transaction seeds the openings the store holds
    /// (R7), and each batch the person's newest own send among its events, so a moved file ranks by the person's use
    /// as a file written live does; nobody else's sends count.
    @Test func theMoveSeedsOpeningsAndOwnSends() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let room = TestIDs.room("used")
        func message(_ name: String, from sender: UserId, at time: Int64) -> TestEvent {
            TestEvent(id: TestIDs.event(name), type: "m.room.message", sender: sender, timestamp: time, content: ["msgtype": "m.text", "body": "hi"])
        }
        try await store.store(
            [message("b1", from: SearchStore.bob, at: 10), message("a1", from: SearchStore.alice, at: 50), message("b2", from: SearchStore.bob, at: 60),
             message("a2", from: SearchStore.alice, at: 70), message("b3", from: SearchStore.bob, at: 90)], in: room)
        try await store.write { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else {
                return
            }
            try txn.execute(TestOpenedWrite.opened, Parameters(nid, Int64(12_345)), effect: .bookkeeping)
        }
        let writer = RecordingMoveWriter()
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)

        // Act
        _ = try await move.step(first: [])
        let walked = try await move.step(first: [])
        await store.close()

        // Assert
        #expect(writer.seededUses == [.opened(room, atMs: 12_345)])
        guard case .walked(let batch, _) = walked else {
            Issue.record("the second step walked nothing")
            return
        }
        #expect(batch.uses == [.sent(room, atMs: 70)])
    }

    /// The conversation a step walked.
    static func conversation(of step: SearchMoveStep) -> RoomId? {
        guard case .walked(let batch, _) = step else {
            return nil
        }
        return batch.conversation
    }
}

/// A stand-in of the search file's writer for the move (`SearchMoveWriting`), until the writer's planner entry lands:
/// it keeps the `move_conversation` rows in memory as the file would (`moved` grows by each batch's events), and
/// records each batch.
final class RecordingMoveWriter: SearchMoveWriting {
    /// The rows.
    private let rows = Mutex<[RoomId: SearchMoveProgress]>([:])
    /// The batches, in order.
    private let written = Mutex<[SearchMoveBatch]>([])
    /// The use facts the first transaction seeded.
    private let seeded = Mutex<[SearchMoveUse]>([])
    /// The batch (counted from 0) that fails as a damaged page, if any.
    private let failingBatch: Int?

    /// An empty file; `failingBatch` fails as a page that failed its seal.
    init(failingBatch: Int? = nil) {
        self.failingBatch = failingBatch
    }

    /// The batches written, in order.
    var batches: [SearchMoveBatch] { written.withLock { $0 } }
    /// The use facts the first transaction seeded.
    var seededUses: [SearchMoveUse] { seeded.withLock { $0 } }

    /// The rows; never moved.
    func moveState() async throws(StoreFailure) -> SearchMoveState {
        SearchMoveState(salt: [1], conversations: rows.withLock { $0 }, moved: false)
    }

    /// One row per conversation, and the seeded use facts.
    func beginMove(_ conversations: [SearchMoveStart], uses: [SearchMoveUse]) async throws(StoreFailure) {
        seeded.withLock { $0 = uses }
        rows.withLock { rows in
            for start in conversations {
                rows[start.room] = SearchMoveProgress(below: start.below, done: false, toMove: start.toMove, moved: 0)
            }
        }
    }

    /// The stand-in has no log to checkpoint.
    func finishMove() async throws(StoreFailure) -> Bool { true }

    /// Records the batch and moves its conversation's row.
    func writeBatch(_ batch: SearchMoveBatch) async throws(StoreFailure) -> SearchMoveBatchWork {
        if let failingBatch, written.withLock({ $0.count }) == failingBatch {
            throw .io(code: 8_202)
        }
        written.withLock { $0.append(batch) }
        rows.withLock { rows in
            let row = rows[batch.conversation]
            rows[batch.conversation] = SearchMoveProgress(
                below: batch.below, done: batch.done, toMove: row?.toMove ?? 0, moved: (row?.moved ?? 0) + batch.events.count)
        }
        return SearchMoveBatchWork(written: batch.events.count, unchanged: 0, statementSteps: 0)
    }
}

/// A test's opening of a conversation (`room_opened`, DC 16), as the window's opening command writes it.
enum TestOpenedWrite: StoreStatement {
    /// One opening.
    case opened

    /// The room and the time.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO room_opened (room_nid, opened_ms) VALUES (?1, ?2)" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}
