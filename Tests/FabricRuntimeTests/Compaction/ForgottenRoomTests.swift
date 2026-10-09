import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 16 "Forgotten rooms": a forgotten room's history leaves in compaction chunks.
@Suite(.scratchDirectory)
struct ForgottenRoomTests {
    /// A room of 1,200 messages is left and forgotten next to a room of 300 that stays. The compaction run deletes the
    /// forgotten room's messages in chunks of at most 500 (500, 500, 200), then its timeline structure, keeping its
    /// state; nothing derived from its messages is left behind, and the other room is untouched.
    @Test func forgottenRoomIsDeletedInChunks() async throws {
        // Arrange
        let store = try await CompactionStore.make()
        let forgotten = try RoomId("!gone:example.org")
        let kept = try RoomId("!kept:example.org")
        try await store.join(forgotten)
        try await store.join(kept)
        try await store.history(1_200, prefix: "x", in: forgotten)
        try await store.history(300, prefix: "k", in: kept)
        let stateBefore = try await store.count(.stateEvents, in: forgotten)
        let keptSearchBefore = try await store.count(.searchRows, in: kept)
        try await store.forget(forgotten)
        let policy = CompactionPolicy.standard.lowered(keptNewestEvents: 5_000, evictableRooms: .every, budget: .fixed(try StoreBytes(1 << 40)))

        // Act
        let outcomes = try await store.drain(store.job(policy: policy))

        // Assert
        #expect(Array(outcomes.prefix(3)) == [.progressed(processed: 500), .progressed(processed: 500), .progressed(processed: 200)])
        #expect(try await store.count(.messages, in: forgotten) == 0)
        #expect(try await store.count(.items, in: forgotten) == 0)
        #expect(try await store.count(.sequences, in: forgotten) == 0)
        #expect(try await store.count(.searchRows, in: forgotten) == 0)
        #expect(try await store.count(.stateEvents, in: forgotten) == stateBefore)
        #expect(try await store.count(.orphanSearchRows) == 0)
        #expect(try await store.count(.orphanDerivedRows) == 0)
        #expect(try await store.count(.messages, in: kept) == 300)
        #expect(try await store.count(.searchRows, in: kept) == keptSearchBefore)
        #expect(!(try await store.read { snapshot throws(StoreFailure) in try ForgottenRoomsProbe.waiting(in: snapshot) }))
        await store.release()
    }
}

/// Whether a forgotten room still waits, as the trigger reads it.
enum ForgottenRoomsProbe {
    /// The compaction job's marks.
    static func waiting(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        !(try JobMarks.next(job: CompactionJob.name, limit: 1, in: snapshot)).isEmpty
    }
}
