import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The batch path (search engine options 4.4; the writer's brief, point 3): history arrives as pages of 250 the store
/// places; the drain writes it in chunks off the store's writer. These tests prove its order and its marks by counted
/// work: chunks and rows, never a clock.
@Suite(.scratchDirectory)
struct SearchFileBatchTests {
    /// The room history pages land in.
    static let history = TestIDs.room("history")
    /// The room a live message lands in.
    static let live = TestIDs.room("live")
    /// Chunks of 250 rows, the newest commit of up to 64 rows ahead, two analysis lanes.
    static let shape = SearchDrainShape(rowsPerChunk: 250, aheadLimit: 64, analysisLanes: 2)

    /// `count` history messages, oldest first, from `start` ms.
    static func page(_ count: Int, from start: Int64, named name: String) -> [TestEvent] {
        (0..<count).map { TestEvent.text("\(name)-\($0)", "history message number \($0) of \(name)", at: start + Int64($0)) }
    }

    /// A live message that arrives behind 1,000 or 4,000 queued history messages is in the search file after the
    /// first chunk in both cases, and that chunk's work does not grow with the queue. Fails if the newest small commit
    /// waits its turn behind the history (the deliberate mistake: nothing taken ahead).
    @Test(arguments: [1_000, 4_000])
    func liveMessageWaitsOneChunkWhateverTheHistory(queued: Int) async throws {
        // Arrange
        let harness = try await SearchFileHarness.make(shape: Self.shape)
        try await harness.store.store(Self.page(queued, from: 1_600_000_000_000, named: "old"), in: Self.history, perTransaction: 250)
        let message = TestEvent.text("now", "urgent reply", at: 1_700_000_000_000)
        try await harness.store.store([message], in: Self.live)
        let backlog = try await harness.live.backlog()

        // Act
        let first = try await harness.live.step()

        // Assert
        #expect(backlog == Int64(queued + 1))
        #expect(try await harness.record(message)?.text == "urgent reply")
        #expect(first.aheadRows == 1)
        #expect(first.rows == 250)
        #expect(first.counts.written == 251)
        await harness.close()
    }

    /// Each chunk commits with its applied commit: after one chunk of a long queue the file holds that chunk's last
    /// commit, and an open after the app ended there redoes only the rest. Fails if a chunk is committed without its
    /// mark (the deliberate mistake: `markApplied` left out), which redoes the whole queue.
    @Test func everyChunkCarriesItsMark() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make(shape: Self.shape)
        let root = harness.store.root
        try await harness.store.store(Self.page(1_000, from: 1_600_000_000_000, named: "marked"), in: Self.history, perTransaction: 250)
        try await harness.live.step()
        let appliedAfterOne = try await harness.appliedCommit()
        await harness.close()

        // Act
        let reopened = try await SearchFileHarness.open(root: root, shape: Self.shape)

        // Assert
        #expect(appliedAfterOne > 0)
        #expect(reopened.recovered.redone == 750)
        #expect(reopened.recovered.written == 750)
        #expect(try await reopened.records().count == 1_000)
        await reopened.close()
    }

    /// The batch path and the live path at once: a long drain of history runs while live messages are stored and
    /// drained beside it; every message ends in the file once with its own tokens, and nothing is left in the outbox
    /// above the applied commit. Fails if two drains apply the same rows at once (a second record, an orphan FTS5 row)
    /// or a live message is lost between them.
    @Test func batchAndLivePathWriteAtOnce() async throws {
        // Arrange
        let harness = try await SearchFileHarness.make(shape: Self.shape)
        let history = Self.page(2_000, from: 1_600_000_000_000, named: "bulk")
        try await harness.store.store(history, in: Self.history, perTransaction: 250)
        let liveMessages = (0..<20).map { TestEvent.text("live-\($0)", "live message \($0)", at: 1_700_000_000_000 + Int64($0)) }

        // Act
        async let batch = harness.drain()
        for message in liveMessages {
            try await harness.store.store([message], in: Self.live)
            try await harness.drain()
        }
        _ = try await batch
        try await harness.drain()

        // Assert
        let records = try await harness.records()
        let dump = try await harness.indexDump()
        #expect(records.count == 2_020)
        #expect(Set(records.map(\.event)).count == 2_020)
        #expect(Set(dump.keys) == Set(records.map(\.key)))
        #expect(try await harness.live.backlog() == 0)
        await harness.close()
    }
}
