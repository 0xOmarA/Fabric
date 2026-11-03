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
        let fixture = try await WorkFixture.fresh()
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
        let fixture = try await WorkFixture.fresh()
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

    /// With 200 and then 2,000 room creations waiting for the path, the engine reads three scheduling snapshots (the
    /// first and one per credential renewal) and holds one at a time: the rows its snapshots hold peak at exactly the
    /// live rows of one snapshot, and once it is quiescent between reconciles no snapshot and no row is held, at either
    /// size. A snapshot kept past its reconcile would leave one live with its rows and double the peak, and so would a
    /// reconcile that kept every live header for its waits (none waits here) or a second `LiveRowBuffer` storage of a
    /// snapshot's rows (each storage counts its rows). A plain array built from the rows, while they are read or from the
    /// snapshot's `LiveRows` afterwards (`Array(snapshot.headers)`), is not counted and does not show here; review keeps
    /// it out. With `reconcileKeepsBesideItsSnapshotOnlyTheHeadersHandlesWaitFor` and `SnapshotRowBufferTests`, this
    /// replaces a footprint reading of the same properties with exact counts, those arrays aside (docs/TESTING.md rule 3).
    @Test func reconcileHoldsOneSnapshotOfRowsAtTwoHundredAndTwoThousandIntents() async throws {
        // Arrange
        var held: [Int: SnapshotCensusReading] = [:]
        var statistics: [Int: EngineLoopStatistics] = [:]
        var engines: [Int: SnapshotCensusEngine] = [:]
        for count in [200, 2_000] {
            engines[count] = try await SnapshotCensusEngine.make(intents: count)
        }

        // Act
        for count in [200, 2_000] {
            let subject = try #require(engines[count])
            _ = try await subject.engine.runUntilQuiescent()
            for _ in 0..<2 {
                subject.harness.conditions.renewCredentials()
                await subject.time.settle()
            }
            held[count] = SnapshotCensusReading(subject.census.snapshot())
            statistics[count] = await subject.engine.statistics
            await subject.engine.stop()
        }

        // Assert
        for count in [200, 2_000] {
            #expect(statistics[count]?.reconciles == 3, "\(count) intents")
            #expect(statistics[count]?.rowsRead == 3 * count, "\(count) intents")
            #expect(statistics[count]?.plansStarted == 0, "\(count) intents")
            #expect(held[count] == SnapshotCensusReading(snapshots: 0, rows: 0, peakRows: count, imbalances: 0), "\(count) intents")
        }
    }

    /// With 200 and then 2,000 room creations waiting for the path and three handles registered before the engine
    /// runs (two on the first creation, one on an intent the store never held), the one reconcile holds the snapshot's
    /// rows and beside them only the header of the one live intent a handle waits for: the rows meter peaks at exactly
    /// the live rows plus one, at either size, and reads 0 once the engine is quiescent, with no handle resolved. A
    /// reconcile that kept every live header for its waits would peak at twice the live rows; with no handle waiting
    /// the peak is the live rows alone (`reconcileHoldsOneSnapshotOfRowsAtTwoHundredAndTwoThousandIntents`).
    @Test func reconcileKeepsBesideItsSnapshotOnlyTheHeadersHandlesWaitFor() async throws {
        // Arrange
        var held: [Int: SnapshotCensusReading] = [:]
        var statistics: [Int: EngineLoopStatistics] = [:]
        var settled: [Int: [IntentOutcome?]] = [:]
        var engines: [Int: SnapshotCensusEngine] = [:]
        var watches: [Int: [IntentWatch]] = [:]
        for count in [200, 2_000] {
            let subject = try await SnapshotCensusEngine.make(intents: count)
            engines[count] = subject
            watches[count] = [
                await subject.engine.watch(subject.seed), await subject.engine.watch(subject.seed),
                await subject.engine.watch(IntentID.random()),
            ]
        }

        // Act
        for count in [200, 2_000] {
            let subject = try #require(engines[count])
            _ = try await subject.engine.runUntilQuiescent()
            held[count] = SnapshotCensusReading(subject.census.snapshot())
            statistics[count] = await subject.engine.statistics
            settled[count] = try #require(watches[count]).map(\.settled)
            await subject.engine.stop()
        }

        // Assert
        for count in [200, 2_000] {
            #expect(statistics[count]?.reconciles == 1, "\(count) intents")
            #expect(statistics[count]?.rowsRead == count, "\(count) intents")
            #expect(settled[count] == [nil, nil, nil], "\(count) intents")
            #expect(held[count] == SnapshotCensusReading(snapshots: 0, rows: 0, peakRows: count + 1, imbalances: 0), "\(count) intents")
        }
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

/// An engine over `count` room creations that wait for the path, counting its scheduling snapshots in a census of its
/// own.
struct SnapshotCensusEngine {
    /// The harness, offline.
    let harness: EngineHarness
    /// The test's clocks.
    let time: ManualTimeSource
    /// The census the engine's snapshots count in.
    let census: ResourceCensus
    /// The engine, not started.
    let engine: IntentEngine
    /// The creation the others were copied from.
    let seed: IntentID

    /// A fresh owner holding `count` room creations, with the path down: one made by the creator and the rest copied
    /// from it by one set-based statement, each with an ID and key of its own. The engine reads only their headers, since
    /// none of them starts while the path is down.
    static func make(intents count: Int) async throws -> SnapshotCensusEngine {
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let harness = try EngineHarness(
            owner: try await WorkFixture.fresh().owner(), server: FakeServer(), conditions: TestConditions(path: .unsatisfied),
            time: time.timeSource)
        let seed = newIntent(CreateRoomKind.self, KeyPayload(key: "seed"))
        _ = try await harness.insert(seed)
        try await harness.owner.write { txn throws(StoreFailure) in
            try txn.execute(IntentCopies.ofSeed, Parameters(Int64(count - 1), seed.id.bytes), effect: .bookkeeping)
        }
        return SnapshotCensusEngine(
            harness: harness, time: time, census: census, engine: harness.engine(census: census), seed: seed.id)
    }
}

/// What a census says about the engine's scheduling snapshots (`work.engineSnapshots`, `work.engineSnapshotRows`).
struct SnapshotCensusReading: Equatable {
    /// Snapshots alive.
    let snapshots: Int
    /// Rows held by live snapshots.
    let rows: Int
    /// The most rows held at once.
    let peakRows: Int
    /// Imbalances of both counts.
    let imbalances: Int

    /// The values given.
    init(snapshots: Int, rows: Int, peakRows: Int, imbalances: Int) {
        self.snapshots = snapshots
        self.rows = rows
        self.peakRows = peakRows
        self.imbalances = imbalances
    }

    /// The reading of `snapshot`.
    init(_ snapshot: CensusSnapshot) {
        let snapshots = CensusName("work.engineSnapshots")
        let rows = CensusName("work.engineSnapshotRows")
        self.init(
            snapshots: snapshot[.live(snapshots)], rows: snapshot[.heldBytes(rows)], peakRows: snapshot.peak(of: rows),
            imbalances: snapshot[.liveImbalances(snapshots)] + snapshot[.heldImbalances(rows)])
    }
}

/// Copies of one intent row, each with a random intent ID and idempotency key and a later creation commit: a queue of
/// thousands of live rows in one statement, for tests whose subject is the engine's reading of the rows rather than
/// their creation.
enum IntentCopies: StoreStatement {
    /// The bound number of copies of the row with the bound ID.
    case ofSeed

    /// The number of copies and the seed's intent ID.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE copy(number) AS (SELECT 1 UNION ALL SELECT number + 1 FROM copy WHERE number < ?1)
        INSERT INTO intent (intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, payload,
                            attempts, last_failure, park_reason, terminal_reason, created_commit, trace)
        SELECT randomblob(16), kind, randomblob(32), lane, lane_seq, state, step, payload_version, payload, attempts,
               last_failure, park_reason, terminal_reason, created_commit + number, trace
        FROM intent, copy WHERE intent_id = ?2
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
