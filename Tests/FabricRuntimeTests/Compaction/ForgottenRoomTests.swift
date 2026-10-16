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
    /// A room of 1,200 messages is left and forgotten next to a room of 300 that stays. The compaction run reads the
    /// forgotten room's events in chunks of at most 500 rows and deletes the messages among them (497 beside the
    /// room's three state events, then 500, then 203), then its timeline structure, keeping its state; nothing
    /// derived from its messages is left behind, and the other room is untouched.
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
        #expect(Array(outcomes.prefix(3)) == [.progressed(processed: 497), .progressed(processed: 500), .progressed(processed: 203)])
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

    /// Law 11, DC 17 "Job chunk transaction": two forgotten rooms of 1,200 messages each, one with 2 members and one
    /// with 6,000 member events it keeps as state, each in a store of its own. Every chunk of the forgotten-rooms
    /// phase reads at most 500 of the room's rows, so the costliest chunk of the large room runs no more
    /// virtual-machine steps than the costliest chunk of the small one (counted, not timed), while both rooms lose
    /// all 1,200 messages and keep all their state.
    @Test func forgottenRoomChunkCostDoesNotGrowWithTheStateItKeeps() async throws {
        // Arrange
        let small = try await CompactionStore.make(named: "small")
        let large = try await CompactionStore.make(named: "large")
        let room = try RoomId("!gone:example.org")
        try await small.join(room)
        try await large.join(room, extraMembers: 6_000)
        try await small.history(1_200, prefix: "x", in: room)
        try await large.history(1_200, prefix: "x", in: room)
        let largeStateBefore = try await large.count(.stateEvents, in: room)
        try await small.forget(room)
        try await large.forget(room)
        let policy = CompactionPolicy.standard.lowered(keptNewestEvents: 5_000, evictableRooms: .every, budget: .fixed(try StoreBytes(1 << 40)))

        // Act
        let smallChunks = try await small.drainMeasuring(small.job(policy: policy)).filter { $0.forgotten == .roomWaiting }
        let largeChunks = try await large.drainMeasuring(large.job(policy: policy)).filter { $0.forgotten == .roomWaiting }
        let smallCostliest = try #require(smallChunks.map(\.steps).max())
        let largeCostliest = try #require(largeChunks.map(\.steps).max())

        // Assert
        #expect(largeCostliest <= smallCostliest, "large \(largeCostliest) steps, small \(smallCostliest) steps")
        #expect(smallChunks.map(\.processedRows).prefix(3).reduce(0, +) == 1_200)
        #expect(try await small.count(.messages, in: room) == 0)
        #expect(try await large.count(.messages, in: room) == 0)
        #expect(largeStateBefore == 6_003)
        #expect(try await large.count(.stateEvents, in: room) == largeStateBefore)
        await small.release()
        await large.release()
    }
}

/// Whether a forgotten room still waits, as the trigger reads it.
enum ForgottenRoomsProbe {
    /// The compaction job's marks.
    static func waiting(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        !(try JobMarks.next(job: CompactionJob.name, limit: 1, in: snapshot)).isEmpty
    }
}
