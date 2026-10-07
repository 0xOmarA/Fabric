import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The engine with the live intents of a large catch-up (about 2,900, BB-A22's agent) (backbone 3.3, 9.1; DC 5.2).
/// Release budgets, run by `scripts/test.sh bench`.
@Suite(.scratchDirectory) struct IntentEngineHandoverBudgetTests {
    /// 2,900 pending independent intents all succeed within 15 s. A reconcile must cost one pass over the live rows:
    /// when admitting each due intent walks every tracked intent, or every event costs its own snapshot, the queue is
    /// quadratic and takes minutes.
    @Test func twentyNineHundredPendingIntentsSucceedWithinBudget() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        try await CatchUpIntents.insert(2_900, through: harness)
        let clock = ContinuousClock()
        let start = clock.now

        // Act
        let running = harness.startEngine()
        try await eventually("every room created", timeout: .seconds(120)) { await server.rooms.count == 2_900 }
        let elapsed = clock.now - start
        await running.stop()
        let live = try await harness.owner.allIntents().filter { $0.state != .succeeded }

        // Assert
        #expect(live.isEmpty)
        #expect(elapsed < .seconds(15))
    }

    /// An engine working through 2,900 pending intents while another writer commits without pause (the catch-up's
    /// segments and notifications) stops within the 300 ms handover budget once cancelled: it neither works through
    /// the events that queued meanwhile nor starts more plans.
    @Test func engineWithTwentyNineHundredLiveIntentsStopsWithinHandoverBudget() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server)
        try await CatchUpIntents.insert(2_900, through: harness)
        let running = harness.startEngine()
        let commits = Task { try await CatchUpIntents.commitUntilCancelled(through: harness.owner) }
        try await eventually("the engine under way", timeout: .seconds(120)) { await server.rooms.count >= 500 }
        let clock = ContinuousClock()
        let start = clock.now

        // Act
        await running.stop()
        let elapsed = clock.now - start
        commits.cancel()
        let committed = try await commits.value
        let created = await server.rooms.count

        // Assert
        #expect(committed > 0)
        #expect((500..<2_900).contains(created))
        #expect(elapsed < .milliseconds(300))
    }
}

/// The intents and the competing commits of a large catch-up, for the engine's budgets.
enum CatchUpIntents {
    /// Inserts `count` independent room creations in one transaction.
    static func insert(_ count: Int, through harness: EngineHarness) async throws {
        let creator = IntentCreator(kinds: harness.kinds)
        let intents = (0..<count).map { newIntent(CreateRoomKind.self, KeyPayload(key: "catch-up-\($0)")) }
        try await harness.owner.write { txn throws(StoreFailure) in
            for intent in intents {
                _ = try creator.insert(intent, in: &txn)
            }
        }
    }

    /// Commits one effect after another until the task is cancelled; returns how many committed.
    static func commitUntilCancelled(through owner: Owner) async throws -> Int {
        let room = try TestRooms.r()
        var committed = 0
        while !Task.isCancelled {
            let name = "segment-\(committed)"
            try await owner.write { txn throws(StoreFailure) in try TestEffects.record(name, room: room, in: &txn) }
            committed += 1
        }
        return committed
    }
}
