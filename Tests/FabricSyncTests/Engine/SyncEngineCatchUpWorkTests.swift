import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import Synchronization
import Testing

/// BB-A22's catch-up as counted work and resumption at every unit (R1-P3, R2-PERFORMANCE-01, C20; docs/TESTING.md
/// rules 4 and 5): the engine applies a large response in units its `SegmentBudget` bounds, each in its own
/// transaction, and a catch-up stopped after any unit and requested again from the same `since` ends with the store an
/// uninterrupted one reaches. The engine is given a lowered budget (room segments of 2 rooms or 6 events, state parts
/// of 3), so a response of a few rooms and one encrypted join is cut into as many units as the production budget cuts
/// one of thousands; the bodies are synthetic, a weaker oracle for server behaviour, exact for Fabric's bounds.
@Suite(.scratchDirectory)
struct SyncEngineCatchUpWorkTests {
    /// One store's catch-up is stopped after its unit 0, requested again and stopped after unit 1 of that request, and
    /// so on through the last unit but one, then requested again to the end: every request starts over from `s1`, so
    /// each one applies again the units the stopped ones committed before it stops one unit further. After every stop
    /// the stored position is still the skeleton's, every request commits its units in order from the first, and
    /// once the store drained its bootstrap it equals the uninterrupted reference: every counted table, the timeline
    /// events and the tracked users. Each stop lands at a different unit boundary, so every boundary is a resumption
    /// point of the same store; the reference committed every unit once, in order.
    @Test func catchUpStoppedAfterEachUnitInTurnAndRequestedAgainEqualsTheUninterruptedStore() async throws {
        // Arrange
        let script = CatchUpScript()
        let units = try SyncBodies.units(script.catchUp(), frame: try SyncBodies.incremental(budget: script.budget)).count
        let reference = try await LocalEngine.make()
        script.install(on: reference.server)
        let referenceUnits = UnitLog(stoppingAfter: .never)
        try await reference.apply(through: "s1", budget: script.budget)
        script.answerCatchUp(on: reference.server)
        try await reference.apply(through: "s2", observer: referenceUnits, budget: script.budget)
        _ = try await BootstrapJob(parts: reference.parts(budget: script.budget), stop: SyncStopSwitch()).drain()
        let expected = try await reference.read { snapshot throws(StoreFailure) in try CatchUpDigest.of(snapshot) }
        let interrupted = try await LocalEngine.make()
        script.install(on: interrupted.server)
        try await interrupted.apply(through: "s1", budget: script.budget)
        script.answerCatchUp(on: interrupted.server)
        var committed: [[Int]] = []
        var stoppedAt: [String?] = []

        // Act
        for unit in 0..<(units - 1) {
            let stop = SyncStopSwitch()
            let log = UnitLog(stoppingAfter: .unit(unit, stop))
            _ = await interrupted.start(interrupted.parts(observer: log, budget: script.budget), stop: stop).stopWhenScriptEnds()
            committed.append(log.indices)
            stoppedAt.append(try await interrupted.read { snapshot throws(StoreFailure) in try EngineStore.position(snapshot) })
        }
        let last = UnitLog(stoppingAfter: .never)
        try await interrupted.apply(through: "s2", observer: last, budget: script.budget)
        _ = try await BootstrapJob(parts: interrupted.parts(budget: script.budget), stop: SyncStopSwitch()).drain()
        let actual = try await interrupted.read { snapshot throws(StoreFailure) in try CatchUpDigest.of(snapshot) }

        // Assert
        #expect(units > 4)
        #expect(referenceUnits.indices == Array(0..<units))
        #expect(committed == (0..<(units - 1)).map { Array(0...$0) })
        #expect(stoppedAt == Array(repeating: "s1", count: units - 1))
        #expect(last.indices == Array(0..<units))
        #expect(actual == expected)
        #expect(expected.timelineEvents == Int64(script.rooms.count * (CatchUpScript.messages + 1) + 1 + 1))
        #expect(expected.trackedUsers == Int64(CatchUpScript.joinMembers + 1 + CatchUpScript.bootstrapMembers))
    }

    /// The same catch-up applied on stores whose skeleton held 10 and then 60 rooms commits the same units, and each
    /// unit's transaction costs the larger store at most 9 more SQLite steps per room it holds more: three steps of a
    /// full scan of one row per room, in at most three projection runs per unit, and nothing heavier, such as a read
    /// of every room's events or members. The skeleton is applied under the production budget, in one unit, since
    /// only the catch-up's units are measured.
    ///
    /// Law 11 asks for more: a unit's steps independent of the rooms already stored, within one step per event of the
    /// response. That bound does not hold yet and is not asserted here: `RoomListOrder` reads every room's upgrade link
    /// (`ListUpgradeLinkQuery.all`, a full scan of `room_summary`, which has no index on `successor_nid`) and
    /// `UnreadCounts` scans as many rows per counted commit, three steps per stored room each. The fix and its gating
    /// count belong to run-17 U-SYNC-MODEL (DC 17).
    @Test func catchUpUnitsCostAtMostNineStepsPerRoomAlreadyStored() async throws {
        // Arrange
        let script = CatchUpScript()
        let units = try SyncBodies.units(script.catchUp(), frame: try SyncBodies.incremental(budget: script.budget)).count
        var work: [Int: [Int64]] = [:]

        // Act
        for stored in [10, 60] {
            let probe = UnitStepsProbe()
            let engine = try await LocalEngine.make(probes: [probe])
            script.install(on: engine.server, extraRooms: stored - script.rooms.count)
            try await engine.apply(through: "s1")
            script.answerCatchUp(on: engine.server)
            probe.reset()
            try await engine.apply(through: "s2", budget: script.budget)
            work[stored] = probe.steps
        }
        let small = work[10] ?? []
        let large = work[60] ?? []

        // Assert
        #expect(units > 4)
        #expect(small.count == units)
        #expect(large.count == units)
        #expect(zip(small, large).allSatisfy { $1 - $0 <= 9 * Int64(60 - 10) }, "\(small) \(large)")
    }
}

/// The indices of the units an engine committed, in order, and the stop it requests after one of them.
private final class UnitLog: SyncObserver {
    /// When the log stops the engine.
    private let stopping: UnitStop
    /// The indices.
    private let committed = Mutex<[Int]>([])

    /// An empty log that stops the engine as `stopping` says.
    init(stoppingAfter stopping: UnitStop) {
        self.stopping = stopping
    }

    /// The indices so far.
    var indices: [Int] {
        committed.withLock { $0 }
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Records a committed unit's index, and requests the terminating stop after the unit the log stops at.
    func progressed(_ progress: SyncProgress) {
        guard case .segmentCommitted(let index, _) = progress else {
            return
        }
        committed.withLock { $0.append(index) }
        if case .unit(index, let stop) = stopping {
            stop.request(.terminating)
        }
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}
}

/// Whether a `UnitLog` stops its engine.
private enum UnitStop: Sendable {
    /// It only records.
    case never
    /// It requests the terminating stop through the switch once the unit of this index committed.
    case unit(Int, SyncStopSwitch)
}

/// A projection over every primary input that records, for each sync-batch transaction it runs in, the SQLite steps
/// the transaction ran up to the end of its projections: a unit's whole work but its `COMMIT`.
private final class UnitStepsProbe: Projection {
    /// `UnitStepsProbe`.
    static let name = ProjectionName("UnitStepsProbe")
    /// The last stage, so it runs after every other statement of the transaction.
    static let stage = ProjectionStage.deferredMarks
    /// Every input but its own output.
    static let inputs = Set(InputKind.allCases).subtracting([output])
    /// Search coverage, which nothing else in these fixtures produces or reads.
    static let output = InputKind.searchCoverage

    /// The steps of each sync-batch transaction since the last reset, in commit order.
    private let log = Mutex<[Int64]>([])

    /// A probe with nothing recorded.
    init() {}

    /// The recorded steps.
    var steps: [Int64] {
        log.withLock { $0 }
    }

    /// Forgets what was recorded.
    func reset() {
        log.withLock { $0 = [] }
    }

    /// Records the transaction's steps when it applies a sync batch.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .syncBatch = txn.origin else {
            return
        }
        let steps = txn.statementSteps
        log.withLock { $0.append(steps) }
    }

    /// Nothing is derived.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}
