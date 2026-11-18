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
    /// nothing for a redacted one or one the store does not hold), the conversation's row (position, records written)
    /// and the batch number; the last batch sets `done` to its own batch number, the mark the store mirrors once a
    /// checkpoint reaches it; the same batch again writes nothing. Fails if the batch's row or mark is not written with
    /// it (the deliberate mistake: the row left out), if `done` is anything but the finishing batch's number, or if the
    /// move plans from anything but the store's present state.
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
        try await harness.live.beginMove([SearchFileMoveStart(room: Self.room, toMove: 3)], uses: [])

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
        #expect(rows[Self.room] == SearchFileMoveRow(below: 41, toMove: 3, moved: 2, done: 0))
        #expect(rowsAfter[Self.room] == SearchFileMoveRow(below: 7, toMove: 3, moved: 2, done: 3))
        #expect(try await harness.metaInteger("moveBatch") == 3)
        await harness.close()
    }

    /// `beginMove` writes one row per conversation with its count to move, nothing walked yet, in one transaction, and
    /// a second `beginMove` keeps the rows it finds. Fails if a conversation is left without its row or its count.
    @Test func beginMoveWritesARowPerConversation() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make()
        let other = TestIDs.room("move-other")

        // Act
        try await harness.live.beginMove(
            [SearchFileMoveStart(room: Self.room, toMove: 12), SearchFileMoveStart(room: other, toMove: 0)],
            uses: [.openedConversation(other, atMs: 1_700_000_000_000)])

        // Assert
        let rows = try await harness.live.moveRows()
        #expect(
            rows == [
                Self.room: SearchFileMoveRow(below: nil, toMove: 12, moved: 0, done: 0),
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
}
