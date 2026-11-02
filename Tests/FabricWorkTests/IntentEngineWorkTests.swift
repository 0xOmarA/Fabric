import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// The engine with the live intents of a large catch-up (about 2,900, BB-A22's agent) as counted work (backbone 3.3,
/// 9.1; DC 5.2; docs/TESTING.md rule 4): a reconcile reads one snapshot holding each live row once, so its steps grow
/// with the live rows and no faster; the queue drains with every intent settled; and a cancelled engine starts no
/// plan and absorbs no event once it stopped, whatever commits arrive, so a yielding owner is never held by its queue.
/// Everything runs on a manual clock: `runUntilQuiescent()` returns once every plan reached a wait.
@Suite(.scratchDirectory)
struct IntentEngineWorkTests {
    /// With 290 and then 2,900 room creations pending while the network path is down, the engine's first and only
    /// reconcile reads every live row once in one snapshot, in steps at most linear in the rows (within one step per
    /// row of the larger queue, for the B-tree levels it gains), and starts no plan: each creation waits for the path.
    @Test func reconcileReadsEachLiveRowOnceInStepsLinearInTheQueue() async throws {
        // Arrange
        var engines: [Int: IntentEngine] = [:]
        for count in [290, 2_900] {
            let harness = try EngineHarness(
                owner: try await WorkFixture.fresh().owner(), server: FakeServer(), conditions: TestConditions(path: .unsatisfied),
                time: ManualTimeSource().timeSource)
            try await Self.insertRoomCreations(count, through: harness)
            engines[count] = harness.engine()
        }
        var statistics: [Int: EngineLoopStatistics] = [:]

        // Act
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [290, 2_900], tolerance: 2_900) { count in
            let engine = try #require(engines[count])
            _ = try await engine.runUntilQuiescent()
            let read = await engine.statistics
            statistics[count] = read
            await engine.stop()
            return read.snapshotSteps
        }

        // Assert
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(statistics[290]?.reconciles == 1)
        #expect(statistics[2_900]?.reconciles == 1)
        #expect(statistics[290]?.rowsRead == 290)
        #expect(statistics[2_900]?.rowsRead == 2_900)
        #expect(statistics[290]?.plansStarted == 0)
        #expect(statistics[2_900]?.plansStarted == 0)
    }

    /// 64 pending independent room creations, sixteen times the four independent slots of the standard limits, all
    /// succeed before the engine is quiescent: every room is created once, no live intent is left and no timer stays
    /// armed. The scale of a large catch-up's queue is the reconcile test's subject; here the slots are refilled
    /// until the queue is empty.
    @Test func sixtyFourIndependentIntentsAllSucceedThroughTheIndependentSlots() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        try await Self.insertRoomCreations(64, through: harness)
        let engine = harness.engine()

        // Act
        let state = try await engine.runUntilQuiescent()
        let live = try await harness.owner.allIntents()
        let rooms = await server.rooms
        await engine.stop()

        // Assert
        #expect(state == .waiting)
        #expect(live.isEmpty)
        #expect(rooms.count == 64)
        #expect(Set(rooms).count == 64)
        #expect(time.sleeperCount == 0)
    }

    /// An engine holding two gated sends of 290 at their freeze (it started each send's compose step and the two
    /// freezes its room-lane slots admit) is stopped; another writer then commits 20 effects and the gate opens. The
    /// stopped engine reads no snapshot, absorbs no event and starts no plan after the stop, every one of the writer's
    /// commits lands, and the 288 sends that never got a slot stay pending.
    @Test func stoppedEngineStartsNoPlanAndAbsorbsNoEventWhileAnotherWriterCommits() async throws {
        // Arrange
        let queue = try await GatedQueue.make(sends: 290)
        _ = try await queue.engine.runUntilQuiescent()
        let atStop = await queue.engine.statistics
        let room = try TestRooms.r()

        // Act
        await queue.engine.stop()
        for index in 0..<20 {
            try await queue.harness.owner.write { txn throws(StoreFailure) in try TestEffects.record("segment-\(index)", room: room, in: &txn) }
        }
        queue.gate.open()
        await queue.time.settle()
        let afterStop = await queue.engine.statistics
        let effects = try await queue.harness.owner.readers.read { snapshot throws(StoreFailure) in
            try (0..<20).map { index throws(StoreFailure) in try snapshot.query(EffectQuery.count, "segment-\(index)").first ?? 0 }
        }.value
        let pending = try await queue.harness.owner.allIntents().filter { $0.state == .pending && $0.attempts == 0 }

        // Assert
        #expect(atStop.plansStarted == 290 + 2)
        #expect(afterStop == atStop)
        #expect(effects == Array(repeating: 1, count: 20))
        #expect(pending.count == 288)
    }

    /// Inserts `count` independent room creations in one transaction.
    static func insertRoomCreations(_ count: Int, through harness: EngineHarness) async throws {
        let creator = IntentCreator(kinds: harness.kinds)
        let intents = (0..<count).map { newIntent(CreateRoomKind.self, KeyPayload(key: "catch-up-\($0)")) }
        try await harness.owner.write { txn throws(StoreFailure) in
            for intent in intents {
                _ = try creator.insert(intent, in: &txn)
            }
        }
    }
}

/// An engine over `sends` gated sends pending in as many rooms, on a manual clock, with two room-lane slots: two
/// plans start and hold at the gate until the test opens it.
private struct GatedQueue {
    /// The engine, not started.
    let engine: IntentEngine
    /// The harness over its owner.
    let harness: EngineHarness
    /// The readiness gate every send waits at.
    let gate: ReadinessGate
    /// The engine's clock.
    let time: ManualTimeSource

    /// Inserts the sends in one transaction and builds the engine.
    static func make(sends count: Int) async throws -> GatedQueue {
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let gate = ReadinessGate()
        var kinds = IntentKindRegistry()
        try kinds.register(GatedSendKind(send: SendKind(server: server), gate: gate, freezes: StepCounter()))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let sends = try (0..<count).map { index in
            newIntent(GatedSendKind.self, SendPayload(room: try RoomId("!w\(index):example.org"), body: "w\(index)", txnId: .generate()))
        }
        let creator = IntentCreator(kinds: kinds)
        try await harness.owner.write { txn throws(StoreFailure) in
            for send in sends {
                _ = try creator.insert(send, in: &txn)
            }
        }
        let engine = harness.engine(limits: RemoteStepLimits(total: 8, roomLanes: 2, independent: 1, maintenance: 1))
        return GatedQueue(engine: engine, harness: harness, gate: gate, time: time)
    }
}
