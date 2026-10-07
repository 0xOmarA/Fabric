import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The engine's loop under a queue of events (backbone 3.3, 9.1; DC 5.2): events that arrive while a snapshot is
/// read share the next snapshot, and a cancelled loop neither works through its queue nor starts anything, so a
/// yielding owner with thousands of live intents after a large catch-up releases within the handover budget.
/// Each test gives the engine a reader pool of one connection and holds that connection open, so the engine's
/// second snapshot waits at a known point while the test queues events behind it.
@Suite(.scratchDirectory) struct EngineBacklogTests {
    /// Twenty control operations made while the engine waits for its second snapshot are absorbed as one batch
    /// and cost exactly one more snapshot, not twenty.
    @Test func eventsQueuedDuringOneSnapshotShareTheNextSnapshot() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let held = try await BacklogEngine.start(fixture)
        try await held.queuePokes(20)

        // Act
        try await held.hold.release()
        try await eventually("the queued batch absorbed") { await held.running.engine.statistics.largestBatch >= 20 }
        await held.running.stop()
        let statistics = await held.running.engine.statistics

        // Assert
        #expect(statistics.reconciles == 3)
        #expect((20...21).contains(statistics.largestBatch))
    }

    /// An engine cancelled while its second snapshot waits, with eight new intents committed and twenty events
    /// queued behind that snapshot, reads no further snapshot and sends no request once the snapshot returns.
    @Test func cancelledEngineReadsNoFurtherSnapshotAndStartsNothing() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let held = try await BacklogEngine.start(fixture)
        for index in 0..<8 {
            _ = try await held.harness.insert(newIntent(CreateRoomKind.self, KeyPayload(key: "room-\(index)")))
        }
        try await held.queuePokes(20)

        // Act
        held.running.cancel()
        try await held.hold.release()
        await held.running.stop()
        let statistics = await held.running.engine.statistics
        let requests = await held.server.requests(of: .createRoom)

        // Assert
        #expect(statistics.reconciles == 2)
        #expect(requests.isEmpty)
    }
}

/// An engine over a one-connection reader pool whose second snapshot waits behind a `ReaderHold`.
struct BacklogEngine {
    /// The harness, with the engine's reader pool.
    let harness: EngineHarness
    /// The fake server of the test kinds.
    let server: FakeServer
    /// The running engine.
    let running: RunningEngine
    /// The hold on the engine's only reader connection.
    let hold: ReaderHold

    /// Starts an engine on `fixture`, lets its first snapshot finish, holds its reader and wakes it, so that its
    /// second snapshot waits for the hold.
    static func start(_ fixture: WorkFixture) async throws -> BacklogEngine {
        let server = FakeServer()
        let owner = try await fixture.owner()
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(1), profile: .host, sealing: fixture.keys)
        let harness = try EngineHarness(
            owner: Owner(writer: owner.writer, readers: readers, feed: owner.feed), server: server)
        let running = harness.startEngine()
        try await eventually("the first snapshot") { await running.engine.statistics.reconciles == 1 }
        let hold = ReaderHold()
        hold.start(on: readers)
        try await eventually("the reader held") { hold.isHolding }
        _ = try await running.engine.cancel(IntentID.random())
        try await eventually("the second snapshot waiting") { await running.engine.statistics.reconciles == 2 }
        return BacklogEngine(harness: harness, server: server, running: running, hold: hold)
    }

    /// Queues `count` wakeups behind the waiting snapshot: each control operation wakes the loop when it returns.
    func queuePokes(_ count: Int) async throws {
        for _ in 0..<count {
            _ = try await running.engine.cancel(IntentID.random())
        }
    }
}
