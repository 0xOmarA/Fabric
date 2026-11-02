import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 16 "Page boundaries": what `TimelineMerge` records for eviction to paginate an evicted range again.
@Suite(.scratchDirectory)
struct PageBoundaryTests {
    /// A busy room's live sync batches each carry a `prev_batch`, but a boundary is recorded only when the newest one
    /// before the batch is at least the spacing's main items away. The rule runs at a spacing of 10 (production's 100
    /// is pinned by `CompactionConstantsTests`, so the room needs a tenth of the messages): 21 messages in 11 batches of
    /// 2 (the last batch holds one) leave exactly three boundaries, on the 1st, the 11th and the 21st message, not one
    /// per batch, and none on the 13th, which a boundary recorded only past the spacing would pick instead.
    @Test func syncBatchesRecordABoundaryAtMostEveryHundredItems() async throws {
        // Arrange
        let store = try await CompactionStore.make(spacing: CompactionStore.spacing(10))
        let room = try RoomId("!busy:example.org")
        try await store.join(room)

        // Act
        try await store.history(21, prefix: "s", in: room, batch: 2)
        let boundaries = try await store.boundaryEvents(of: room)

        // Assert
        #expect(boundaries == ["$s0", "$s10", "$s20"])
        await store.release()
    }
}
