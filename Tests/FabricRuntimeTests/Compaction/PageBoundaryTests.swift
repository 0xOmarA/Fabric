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
    /// before the batch is at least production's 100 main items away: 201 messages in 21 batches of 10 (the last batch
    /// holds one) leave exactly three boundaries, on the 1st, the 101st and the 201st message, not one per batch.
    @Test func syncBatchesRecordABoundaryAtMostEveryHundredItems() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let room = try RoomId("!busy:example.org")
        try await store.join(room)

        // Act
        try await store.history(201, prefix: "s", in: room, batch: 10)
        let boundaries = try await store.boundaryEvents(of: room)

        // Assert
        #expect(boundaries == ["$s0", "$s100", "$s200"])
        await store.release()
    }
}
