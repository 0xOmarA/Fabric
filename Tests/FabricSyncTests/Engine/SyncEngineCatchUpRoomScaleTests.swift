import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// Law 11 for a catch-up (DC 4.1, DC 17; docs/TESTING.md rule 4): a unit of sync work costs its own change, never the
/// rooms already stored. The same catch-up, cut into units by a lowered `SegmentBudget` (`CatchUpScript`), is applied
/// on stores whose skeleton held 5 and then 50 rooms (n and 10n, docs/TESTING.md rule 4); the rooms the catch-up does not
/// name are only stored.
@Suite(.scratchDirectory)
struct SyncEngineCatchUpRoomScaleTests {
    /// Each unit's transaction runs exactly as many SQLite steps on the store of 50 rooms as on the store of 5: no
    /// projection reads a row per stored room (`RoomListOrder` follows the upgrade links of the changed rooms only, by
    /// `room_summary_successor`, and `UnreadCounts` reads only the rooms the commit marks). The skeleton is applied under
    /// the production budget, in one unit, since only the catch-up's units are measured.
    @Test func catchUpUnitStepsAreEqualOnStoresOfFiveAndFiftyRooms() async throws {
        // Arrange
        let script = CatchUpScript()
        let units = try SyncBodies.units(script.catchUp(), frame: try SyncBodies.incremental(budget: script.budget)).count
        var work: [Int: [Int64]] = [:]

        // Act
        for stored in [5, 50] {
            let probe = UnitStepsProbe()
            let engine = try await LocalEngine.make(probes: [probe])
            script.installSkeleton(on: engine.server, storedRooms: stored)
            try await engine.apply(through: "s1")
            script.answerCatchUp(on: engine.server)
            probe.reset()
            try await engine.apply(through: "s2", budget: script.budget)
            work[stored] = probe.steps
        }
        let small = work[5] ?? []
        let large = work[50] ?? []

        // Assert
        #expect(units > 4)
        #expect(small.count == units)
        #expect(large == small, "\(small) \(large)")
    }
}

extension CatchUpScript {
    /// Answers as `install(on:)` with a skeleton of `storedRooms` rooms: the script's ordinary rooms, the bootstrap
    /// room and as many more ordinary rooms the catch-up never names, each with its creation state, the own join and
    /// one message.
    fileprivate func installSkeleton(on server: ScriptedSyncServer, storedRooms: Int) {
        let me = LocalEngine.me.rawValue
        let others = (0..<(storedRooms - rooms.count - 1)).map { "!stored\($0):example.org" }
        let skeletonRooms = (rooms + others + [bootstrapRoom]).map { room in
            SyntheticSync.room(
                room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: room == bootstrapRoom) + [SyntheticSync.ownJoin(of: room, user: me)],
                timeline: [SyntheticSync.message("$skeleton_\(room)", sender: me, body: "latest")])
        }
        server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: skeletonRooms)))
        let state = SyntheticSync.baseState(room: bootstrapRoom, creator: me, encrypted: true)
            + SyntheticSync.members(of: bootstrapRoom, count: Self.bootstrapMembers) + [SyntheticSync.ownJoin(of: bootstrapRoom, user: me)]
        server.answerChunk(of: bootstrapRoom, with: SyntheticSync.room(bootstrapRoom, state: state, timeline: []))
        server.answerOtherChunks { room in
            SyntheticSync.room(room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)], timeline: [])
        }
    }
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
