import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The engine's loop under a queue of events (backbone 3.3, 9.1; DC 5.2): events that arrive while a snapshot is
/// read share the next snapshot, and a cancelled loop neither works through its queue nor starts anything, so a
/// yielding owner with thousands of live intents after a large catch-up releases within the handover budget.
/// Each test holds the engine's second scheduling snapshot inside its read (`SnapshotStop` at the second start-order
/// read of one live `SnapshotStopKind` intent, which waits for the path), so events queue behind it at a known point.
/// Everything runs on a manual clock and nothing polls.
@Suite(.scratchDirectory) struct EngineBacklogTests {
    /// Twenty control operations made while the engine reads its second snapshot are absorbed as one batch and cost
    /// exactly one more snapshot, not twenty. The batch is exactly their twenty pokes and one store change carrying
    /// their twenty commits: the second snapshot was started by a credential renewal, one condition event with no
    /// commit, so nothing else is queued behind it. Once the engine is quiescent no further snapshot follows.
    @Test func eventsQueuedDuringOneSnapshotShareTheNextSnapshot() async throws {
        // Arrange
        let time = ManualTimeSource()
        let backlog = try await BacklogEngine.make(time: time)
        let engine = backlog.harness.engine()
        _ = try await engine.runUntilQuiescent()
        let afterTheFirstSnapshot = await engine.statistics
        backlog.harness.conditions.renewCredentials()
        await backlog.stop.stopped()
        try await backlog.queuePokes(20, on: engine)

        // Act
        backlog.stop.release()
        let state = try await engine.runUntilQuiescent()
        let statistics = await engine.statistics
        await engine.stop()

        // Assert
        #expect(afterTheFirstSnapshot.reconciles == 1)
        #expect(state == .waiting)
        #expect(statistics.reconciles == 3)
        #expect(statistics.largestBatch == 21)
        #expect(statistics.eventsAbsorbed == 22)
        #expect(backlog.stop.reads == 3)
    }

    /// An engine cancelled inside its second snapshot, which the path coming up during its first snapshot started, with
    /// eight new room creations committed and twenty events queued behind that snapshot, reads no further snapshot and
    /// sends no request once the snapshot returns: not even for the creation that was due in that snapshot. The path
    /// comes up only once the first snapshot is in hand, so that snapshot is read offline and the path's event is the
    /// one batch the second snapshot absorbs, whichever way the engine's start and the test's task interleave.
    @Test func cancelledEngineReadsNoFurtherSnapshotAndStartsNothing() async throws {
        // Arrange
        let time = ManualTimeSource()
        let backlog = try await BacklogEngine.make(time: time)
        let running = backlog.stop.start(backlog.harness.engine())
        await backlog.stop.passed(reads: 1)
        backlog.harness.conditions.setPath(.satisfied)
        await backlog.stop.stopped()
        for index in 0..<8 {
            _ = try await backlog.harness.insert(newIntent(CreateRoomKind.self, KeyPayload(key: "room-\(index)")))
        }
        try await backlog.queuePokes(20, on: running.engine)

        // Act
        backlog.stop.release()
        await running.stop()
        let statistics = await running.engine.statistics
        let requests = await backlog.server.requests
        let untried = try await backlog.harness.owner.allIntents().filter { $0.state == .pending && $0.attempts == 0 }

        // Assert
        #expect(statistics.reconciles == 2)
        #expect(statistics.eventsAbsorbed == 1)
        #expect(statistics.plansStarted == 0)
        #expect(requests.isEmpty)
        #expect(untried.count == 9)
    }
}

/// An owner holding one live `SnapshotStopKind` intent that waits for the path, whose second start-order read holds its
/// snapshot.
struct BacklogEngine {
    /// The harness, offline at first.
    let harness: EngineHarness
    /// The fake server of the test kinds.
    let server: FakeServer
    /// The stop at the second scheduling snapshot.
    let stop: SnapshotStop

    /// A fresh owner on `time` with the path down and one room creation of the stopping kind.
    static func make(time: ManualTimeSource) async throws -> BacklogEngine {
        let server = FakeServer()
        let stop = SnapshotStop(atRead: 2)
        var kinds = try TestRegistry.kinds(server: server)
        try kinds.register(SnapshotStopKind(fetch: RankedFetchKind(server: server, board: RankingBoard()), stop: stop))
        let harness = EngineHarness(
            owner: try await WorkFixture.fresh().owner(), kinds: kinds, conditions: TestConditions(path: .unsatisfied),
            time: time.timeSource)
        _ = try await harness.insert(newIntent(SnapshotStopKind.self, KeyPayload(key: "held")))
        return BacklogEngine(harness: harness, server: server, stop: stop)
    }

    /// Queues `count` wakeups behind the held snapshot: each control operation commits and wakes the loop when it
    /// returns.
    func queuePokes(_ count: Int, on engine: IntentEngine) async throws {
        for _ in 0..<count {
            _ = try await engine.cancel(IntentID.random())
        }
    }
}
