import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

/// An acquisition that waits for another holder's lock (backbone 3.2, 3.7): the wait is an external one, so a tracked
/// acquirer counts as idle and is listed as waiting on the lock, and the next owner gets the next generation.
@Suite(.scratchDirectory)
struct LeaseWaitTests {
    /// While the app holds the store, a waiting acquisition is parked at the external wait `store.lock` (the activity is
    /// quiescent, and not idle); once the app releases, the waiting host owns the store with the app's generation plus one.
    @Test func waitingAcquisitionOwnsWithTheNextGenerationOnceTheHolderReleases() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let holder = try await fixture.writer(role: .app)
        let activity = Activity.tracked()
        let acquirer = fixture.acquirer()
        let store = fixture.store
        let waiter = activity.throwingRoot("test.acquire") {
            try await acquirer.acquire(store, as: .host, wait: .untilReleased).generation
        }
        await activity.quiescent()
        let whileHeld = activity.snapshot

        // Act
        await holder.release()
        let generation = try await waiter.value
        let afterRelease = activity.snapshot

        // Assert
        #expect(whileHeld?.parked == ["test.acquire"])
        #expect(whileHeld?.external == ["store.lock"])
        #expect(generation.value == holder.generation.value + 1)
        #expect(afterRelease?.live == 0)
    }
}
