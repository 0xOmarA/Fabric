import FabricCore
@testable import FabricSearchEngine
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The move's calls on the search file's writer (search move sections 2 and 6): a batch of a conversation's events,
/// planned from what the store holds now, written with the conversation's `move_conversation` row and the file's move
/// batch number in one transaction, through the gate the live drain uses.
@Suite(.scratchDirectory)
struct SearchFileMoveTests {
    /// The conversation moved.
    static let room = TestIDs.room("move")

    /// A batch writes the records of its events as the store holds them now (the edited text of an edited message,
    /// nothing for a redacted one or one the store does not hold), the conversation's row (position, events handed over)
    /// and the batch number; the last batch sets `done` to its own batch number, the mark the store mirrors once a
    /// checkpoint reaches it; the same batch again writes nothing. Fails if the batch's row or mark is not written with
    /// it (the deliberate mistake: the row left out), if `done` is anything but the finishing batch's number, if
    /// `moved` counts records written rather than the events handed over (a skipped event would keep it below
    /// `to_move` for good), or if the move plans from anything but the store's present state.
    @Test func aBatchWritesItsRecordsRowAndMarkTogether() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let plain = TestEvent.text("move-plain", "quarterly figures", at: 1_700_000_000_000)
        let edited = TestEvent.text("move-edited", "draft wording", at: 1_700_000_001_000)
        let edit = TestEvent.edit("move-edit", of: edited, body: "final wording", at: 1_700_000_002_000)
        let redacted = TestEvent.text("move-redacted", "withdrawn words", at: 1_700_000_003_000)
        try await harness.store.store([plain, edited, redacted], in: Self.room)
        try await harness.store.edit(edited, with: edit, in: Self.room)
        try await harness.store.redact(redacted, in: Self.room)
        let unknown = TestIDs.event("move-never-stored")
        let events = [redacted.id, edit.id, edited.id, plain.id, unknown]
        try await harness.live.beginMove([SearchFileMoveStart(room: Self.room, toMove: 5)], uses: [])

        // Act
        let first = try await harness.live.writeMoveBatch(conversation: Self.room, events: events, below: 41, done: false, uses: [])
        let rows = try await harness.live.moveRows()
        let second = try await harness.live.writeMoveBatch(conversation: Self.room, events: events, below: 9, done: false, uses: [])
        let third = try await harness.live.writeMoveBatch(conversation: Self.room, events: [], below: 7, done: true, uses: [])
        let rowsAfter = try await harness.live.moveRows()

        // Assert
        let records = try await harness.records()
        #expect(Set(records.map(\.event)) == [plain.id.rawValue, edited.id.rawValue])
        #expect(try await harness.record(edited)?.text == "final wording")
        #expect(try await harness.events(withWord: "withdrawn").isEmpty)
        #expect(first.written == 2)
        #expect(first.skipped >= 1)
        #expect(second.written == 0)
        #expect(second.unchanged == 2)
        #expect(third.written == 0)
        #expect(rows[Self.room] == SearchFileMoveRow(below: 41, toMove: 5, moved: 5, done: 0))
        #expect(rowsAfter[Self.room] == SearchFileMoveRow(below: 7, toMove: 5, moved: 10, done: 3))
        #expect(try await harness.metaInteger("moveBatch") == 3)
        await harness.close()
    }

    /// `beginMove` writes one row per conversation with its count to move and where its walk starts, nothing walked
    /// yet, in one transaction. Fails if a conversation is left without its row, its count or its starting position.
    @Test func beginMoveWritesARowPerConversation() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let other = TestIDs.room("move-other")

        // Act
        try await harness.live.beginMove(
            [SearchFileMoveStart(room: Self.room, toMove: 12, below: 900), SearchFileMoveStart(room: other, toMove: 0)],
            uses: [.openedConversation(other, atMs: 1_700_000_000_000)])

        // Assert
        let rows = try await harness.live.moveRows()
        #expect(
            rows == [
                Self.room: SearchFileMoveRow(below: 900, toMove: 12, moved: 0, done: 0),
                other: SearchFileMoveRow(below: nil, toMove: 0, moved: 0, done: 0),
            ])
        #expect(try await harness.uses().conversationOpenings == [1_700_000_000_000])
        await harness.close()
    }

    /// A batch and a live drain over the same events at once leave one record each and no FTS5 row without a record:
    /// both go through the file's one gate. Fails if the move writes outside the gate.
    @Test func aBatchAndALiveDrainShareTheGate() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let messages = (0..<300).map { TestEvent.text("shared-\($0)", "shared message \($0)", at: 1_700_000_000_000 + Int64($0)) }
        try await harness.store.store(messages, in: Self.room)
        try await harness.live.beginMove([SearchFileMoveStart(room: Self.room, toMove: 300)], uses: [])

        // Act
        async let moved = harness.live.writeMoveBatch(
            conversation: Self.room, events: messages.map(\.id), below: nil, done: true, uses: [])
        try await harness.drain()
        _ = try await moved

        // Assert
        let records = try await harness.records()
        let dump = try await harness.indexDump()
        #expect(records.count == 300)
        #expect(Set(dump.keys) == Set(records.map(\.key)))
        await harness.close()
    }

    /// On a damaged file a batch fails with `io(code: 8202)` and writes nothing, so the caller starts a new file.
    /// Fails if a damaged file takes a batch.
    @Test func aDamagedFileRefusesTheBatch() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let message = TestEvent.text("move-damaged", "never written", at: 1_700_000_000_000)
        try await harness.store.store([message], in: Self.room)
        await harness.live.recordDamage()

        // Act
        var failure: StoreFailure?
        do {
            _ = try await harness.live.writeMoveBatch(conversation: Self.room, events: [message.id], below: nil, done: true, uses: [])
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == .io(code: 8202))
        #expect(try await harness.records().isEmpty)
        #expect(try await harness.live.moveRows().isEmpty)
        await harness.close()
    }

    /// The store records the file's salt as moved (`SearchStateKey.moved`) only once every conversation's walk ended
    /// and a checkpoint made the finishing batch durable (`checkpointedMoveBatch`), and a generation change forgets it.
    /// Fails if the mirror follows the file's own `done` instead of the checkpoint (the deliberate mistake: reading
    /// `moveBatch`), which a power cut could take back while the store already says moved.
    @Test func theStoreSaysMovedOnlyOnceTheFinishIsCheckpointed() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let other = TestIDs.room("move-mirror-other")
        let salt = [UInt8](repeating: 7, count: 16)
        try await harness.live.beginMove(
            [SearchFileMoveStart(room: Self.room, toMove: 0), SearchFileMoveStart(room: other, toMove: 0)], uses: [])
        _ = try await harness.live.writeMoveBatch(conversation: Self.room, events: [], below: nil, done: true, uses: [])

        // Act
        let oneLeft = try await harness.live.mirrorMoved(salt: salt)
        _ = try await harness.live.writeMoveBatch(conversation: other, events: [], below: nil, done: true, uses: [])
        let notCheckpointed = try await harness.live.mirrorMoved(salt: salt)
        try await Self.checkpointMoveBatch(1, in: harness)
        let firstOnly = try await harness.live.mirrorMoved(salt: salt)
        let rows = try await harness.live.moveRows()
        try await harness.store.store([TestEvent.text("mirror-before", "before the finish", at: 1_700_000_000_000)], in: Self.room)
        let movedBefore = try await Self.storeMoved(harness)
        try await Self.checkpointMoveBatch(2, in: harness)
        let finished = try await harness.live.mirrorMoved(salt: salt)
        try await harness.store.store([TestEvent.text("mirror-after", "after the finish", at: 1_700_000_001_000)], in: Self.room)
        let movedAfter = try await Self.storeMoved(harness)

        // Assert
        #expect(!oneLeft)
        #expect(!notCheckpointed)
        #expect(!firstOnly)
        #expect(rows[Self.room]?.isMoved(checkpointed: 1) == true)
        #expect(rows[other]?.isMoved(checkpointed: 1) == false)
        #expect(movedBefore == nil)
        #expect(finished)
        #expect(movedAfter == salt)
        #expect(harness.progress.movedSalt == salt)
        let next = try await SearchFileOutboxTests.copy(harness, at: 0, named: "next.sqlite")
        _ = try await harness.live.finishGenerationChange(next)
        #expect(harness.progress.movedSalt == nil)
        await harness.close()
        await next.close()
    }

    /// The move (`SearchMove`) run against the real writer through the seam (`SearchFileMoveWriter`): the begin
    /// counts each conversation's walk events, the walk moves every message into the file in batches until `moved`
    /// reaches `to_move` and every row is done, a message arriving after the begin is left to the live path, and the
    /// store says moved only once the finish is checkpointed and a store transaction followed. Fails if the seam loses a
    /// start's position (the deliberate mistake: the walk starting from the top, which takes the newer message), its
    /// count or a batch's events, or never mirrors the finish (the deliberate mistake: no `mirrorMoved`).
    @Test func theMoveRunsThroughTheWriter() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let other = TestIDs.room("move-run-other")
        let here = (0..<300).map { TestEvent.text("run-\($0)", "moved message \($0)", at: 1_700_000_000_000 + Int64($0)) }
        let there = (0..<3).map { TestEvent.text("run-other-\($0)", "other message \($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await harness.store.store(here, in: Self.room)
        try await harness.store.store(there, in: other)
        let salt = [UInt8](repeating: 9, count: 16)
        let writer = SearchFileMoveWriter(live: harness.live, readers: harness.store.readers, salt: salt)
        let move = SearchMove(readers: harness.store.readers, writer: writer, me: SearchStore.alice)

        // Act
        var steps: [SearchMoveStep] = []
        steps.append(try await move.step(first: []))
        try await harness.store.store([TestEvent.text("run-newer", "arrived after the begin", at: 1_700_000_150_000)], in: Self.room)
        while steps.count < 12, steps.last != .finished {
            steps.append(try await move.step(first: []))
        }
        let rows = try await harness.live.moveRows()
        let movedAfterWalk = try await Self.storeMoved(harness)
        try await Self.checkpointMoveBatch(try await harness.metaInteger("moveBatch") ?? 0, in: harness)
        let checkpointed = try await writer.moveState()
        try await harness.store.store([TestEvent.text("run-late", "after the move", at: 1_700_000_200_000)], in: other)
        let mirrored = try await writer.moveState()
        let afterMirror = try await move.step(first: [])

        // Assert
        #expect(steps.first == .begun(conversations: 2))
        #expect(steps.last == .finished)
        #expect(steps.count == 5)
        #expect(rows[Self.room].map { [$0.toMove, $0.moved] } == [300, 300])
        #expect(rows[other].map { [$0.toMove, $0.moved] } == [3, 3])
        #expect(rows.values.allSatisfy { $0.done > 0 })
        #expect(try await harness.records().count == 303)
        #expect(movedAfterWalk == nil)
        #expect(!checkpointed.moved)
        #expect(mirrored.moved)
        #expect(afterMirror == .finished)
        await harness.close()
    }

    /// Writes `batch` as the file's `checkpointedMoveBatch`, as the checkpointer of an attached file does after a pass
    /// that copied every frame.
    static func checkpointMoveBatch(_ batch: Int64, in harness: SearchFileHarness) async throws {
        try await harness.file.write { txn throws(StoreFailure) in
            try txn.execute(SearchMetaStatement.set, .integer(.checkpointedMoveBatch, batch))
        }
    }

    /// The store's `SearchStateKey.moved`.
    static func storeMoved(_ harness: SearchFileHarness) async throws -> [UInt8]? {
        try await harness.store.read { txn throws(StoreFailure) in try txn.query(StoreMovedProbe.value, NoBindings()).first }
    }
}

/// The store's `SearchStateKey.moved`, as bytes.
enum StoreMovedProbe: StoreQuery {
    /// The value.
    case value

    /// No parameters.
    typealias Bindings = NoBindings
    /// The salt.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = 'moved'" }
    /// The search module.
    var module: SchemaModuleID { .search }
}
