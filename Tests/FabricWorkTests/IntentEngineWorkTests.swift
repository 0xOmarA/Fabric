import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// The engine with the live intents of a large catch-up (about 2,900, BB-A22's agent) as counted work (backbone 3.3,
/// 9.1; DC 5.2; docs/TESTING.md rule 4): a reconcile reads one snapshot holding each live row once, so its steps grow
/// with the live rows and no faster, and its admission visits each tracked intent a bounded number of times; the queue
/// drains with every intent settled; and an engine cancelled while it reads a snapshot starts no plan and absorbs no
/// event, whatever commits arrive meanwhile, so a yielding owner is never held by its queue. Everything runs on a
/// manual clock: `runUntilQuiescent()` returns once every plan reached a wait, and the cancelled engine's snapshot is
/// held by a `SnapshotStop` until the test releases it.
@Suite(.scratchDirectory)
struct IntentEngineWorkTests {
    /// With 290 and then 2,900 room creations pending while the network path is down, the engine's first and only
    /// reconcile reads every live row once in one snapshot, in steps at most linear in the rows (within one step per
    /// row of the larger queue, for the B-tree levels it gains), and starts no plan: each creation waits for the path.
    /// Its passes over the tracking table (the busy scan, the forgetting of rows no longer live, the count of the slots
    /// in use) visit at most three entries per row read. A creation waiting for the path never reaches slot admission;
    /// `reconcileWithNoSlotFreeCostsAtMostThreeTrackingVisitsPerLiveRow` counts the work of admission itself.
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
        #expect(try #require(statistics[290]).trackingVisits <= 3 * 290)
        #expect(try #require(statistics[2_900]).trackingVisits <= 3 * 2_900)
    }

    /// With 290 and then 2,900 room creations pending, the path up and limits that admit no independent step, the
    /// engine's first and only reconcile walks every due creation through slot admission and starts none: every
    /// creation stays pending with no attempt. The slots in use are counted once per reconcile and kept current, so
    /// the reconcile's passes over the tracking table visit at most three entries per row read; recounting the slots
    /// in use for each due creation it admits or refuses would visit about 4.2 million entries at 2,900.
    @Test func reconcileWithNoSlotFreeCostsAtMostThreeTrackingVisitsPerLiveRow() async throws {
        // Arrange
        let noIndependentSlot = RemoteStepLimits(total: 8, roomLanes: 6, independent: 0, maintenance: 1)
        var harnesses: [Int: EngineHarness] = [:]
        var engines: [Int: IntentEngine] = [:]
        for count in [290, 2_900] {
            let harness = try EngineHarness(
                owner: try await WorkFixture.fresh().owner(), server: FakeServer(), conditions: TestConditions(path: .satisfied),
                time: ManualTimeSource().timeSource)
            try await Self.insertRoomCreations(count, through: harness)
            harnesses[count] = harness
            engines[count] = harness.engine(limits: noIndependentSlot)
        }
        var statistics: [Int: EngineLoopStatistics] = [:]
        var untried: [Int: Int] = [:]

        // Act
        for count in [290, 2_900] {
            let engine = try #require(engines[count])
            let harness = try #require(harnesses[count])
            _ = try await engine.runUntilQuiescent()
            statistics[count] = await engine.statistics
            await engine.stop()
            untried[count] = try await harness.owner.allIntents().filter { $0.state == .pending && $0.attempts == 0 }.count
        }

        // Assert
        for count in [290, 2_900] {
            let read = try #require(statistics[count])
            #expect(read.reconciles == 1, "\(count) intents")
            #expect(read.rowsRead == count, "\(count) intents")
            #expect(read.plansStarted == 0, "\(count) intents")
            #expect(read.trackingVisits <= 3 * read.rowsRead, "\(count) intents: \(read.trackingVisits) visits")
            #expect(untried[count] == count)
        }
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

    /// An engine is cancelled while its first scheduling snapshot is in hand, with 290 independent room creations
    /// pending and the path up, and another writer commits 20 effects while that snapshot is held. Once the snapshot
    /// returns, the cancelled engine starts no plan, absorbs none of the queued events and reads no further snapshot:
    /// no room is created, every creation stays pending with no attempt, and every one of the writer's commits lands.
    @Test func engineCancelledDuringItsSnapshotStartsNoPlanAndAbsorbsNoQueuedEvent() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let stop = SnapshotStop()
        var kinds = IntentKindRegistry()
        try kinds.register(SnapshotStopKind(fetch: RankedFetchKind(server: server, board: RankingBoard()), stop: stop))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: ManualTimeSource().timeSource)
        let creator = IntentCreator(kinds: kinds)
        let intents = (0..<290).map { newIntent(SnapshotStopKind.self, KeyPayload(key: "catch-up-\($0)")) }
        try await harness.owner.write { txn throws(StoreFailure) in
            for intent in intents {
                _ = try creator.insert(intent, in: &txn)
            }
        }
        let room = try TestRooms.r()

        // Act
        let running = stop.start(harness.engine())
        await stop.stopped()
        for index in 0..<20 {
            try await harness.owner.write { txn throws(StoreFailure) in try TestEffects.record("segment-\(index)", room: room, in: &txn) }
        }
        stop.release()
        await running.stop()
        let statistics = await running.engine.statistics
        let effects = try await harness.owner.readers.read { snapshot throws(StoreFailure) in
            try (0..<20).map { index throws(StoreFailure) in try snapshot.query(EffectQuery.count, "segment-\(index)").first ?? 0 }
        }.value
        let pending = try await harness.owner.allIntents().filter { $0.state == .pending && $0.attempts == 0 }
        let rooms = await server.rooms

        // Assert
        #expect(stop.reads == 1)
        #expect(statistics.reconciles == 1)
        #expect(statistics.plansStarted == 0)
        #expect(statistics.eventsAbsorbed == 0)
        #expect(rooms.isEmpty)
        #expect(pending.count == 290)
        #expect(effects == Array(repeating: 1, count: 20))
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
