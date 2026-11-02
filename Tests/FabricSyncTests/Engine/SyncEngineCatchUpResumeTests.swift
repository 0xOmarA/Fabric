import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// BB-A22's resumption clause in one process (R1-P3, R2-PERFORMANCE-01, C20): a catch-up stopped at a unit boundary,
/// as a terminating process stops, and requested again from the same `since` by a new engine ends with a store equal
/// to one that applied it uninterrupted. The engine is given a lowered `SegmentBudget` (room segments of 2 rooms or 6
/// events, state parts of 3), so a catch-up of a few rooms and one encrypted join is cut into as many units as the
/// production budget cuts one of thousands; the bodies are synthetic, a weaker oracle for server behaviour, exact for
/// Fabric's bounds. The units each response is cut into are the normaliser's (`SegmentCursor` over the same body and
/// budget), so the commit counts below are exact.
@Suite(.scratchDirectory)
struct SyncEngineCatchUpResumeTests {
    /// The catch-up is stopped after its unit 3 committed, while the stored position is still the skeleton's; the
    /// next engine applies the whole response again from `s1`, and after both stores drained their bootstrap, every
    /// counted table and every room's order equal the reference's.
    @Test func catchUpStoppedAtAUnitBoundaryAndRequestedAgainEqualsTheUninterruptedStore() async throws {
        // Arrange
        let script = CatchUpScript()
        let reference = try await LocalEngine.make()
        let interrupted = try await LocalEngine.make()
        script.install(on: reference.server)
        script.install(on: interrupted.server)
        let units = try SyncBodies.units(script.catchUp(), frame: try SyncBodies.incremental(budget: script.budget)).count
        let referenceUnits = CommittedUnits()
        let resumedUnits = CommittedUnits()
        try await reference.apply(through: "s1", budget: script.budget)
        script.answerCatchUp(on: reference.server)
        try await reference.apply(through: "s2", observer: referenceUnits, budget: script.budget)
        _ = try await BootstrapJob(parts: reference.parts(budget: script.budget), stop: SyncStopSwitch()).drain()
        try await interrupted.apply(through: "s1", budget: script.budget)
        script.answerCatchUp(on: interrupted.server)

        // Act
        let stop = SyncStopSwitch()
        let killer = KillAfterUnit(unit: 3, stop: stop)
        let killed = await interrupted.start(interrupted.parts(observer: killer, budget: script.budget), stop: stop).stopWhenScriptEnds()
        let stoppedAt = try await interrupted.read { snapshot throws(StoreFailure) in try EngineStore.position(snapshot) }
        try await interrupted.apply(through: "s2", observer: resumedUnits, budget: script.budget)
        _ = try await BootstrapJob(parts: interrupted.parts(budget: script.budget), stop: SyncStopSwitch()).drain()
        let expected = try await reference.read { snapshot throws(StoreFailure) in try CatchUpDigest.of(snapshot) }
        let actual = try await interrupted.read { snapshot throws(StoreFailure) in try CatchUpDigest.of(snapshot) }

        // Assert
        #expect(units > 4)
        #expect(killer.fired)
        #expect(killed == .endedFirst(.success(.terminating)))
        #expect(stoppedAt == "s1")
        #expect(referenceUnits.indices == Array(0..<units))
        #expect(resumedUnits.indices == Array(0..<units))
        #expect(actual == expected)
        #expect(expected.timelineEvents == Int64(script.rooms.count * (CatchUpScript.messages + 1) + 1 + 1))
        #expect(expected.trackedUsers == Int64(CatchUpScript.joinMembers + 1 + CatchUpScript.bootstrapMembers))
        #expect(interrupted.server.requests.map(\.since?.rawValue) == [nil, "s1", "s1", "s1", "s2"])
    }
}

/// The scripted responses of the resumption test: a skeleton of three ordinary rooms and one encrypted room the
/// bootstrap fills, a catch-up of three messages in each ordinary room plus the join of an encrypted room with six
/// other members, and the bootstrap chunks.
struct CatchUpScript {
    /// The ordinary rooms.
    let rooms = (0..<3).map { "!r\($0):example.org" }
    /// The encrypted room joined during the catch-up.
    let bigJoin = "!join:example.org"
    /// The encrypted room the bootstrap fetches with its members.
    let bootstrapRoom = "!boot:example.org"
    /// Room segments of 2 rooms or 6 events, state parts of 3 events.
    let budget = try! SegmentBudget(toDeviceEvents: 100, rooms: 2, events: 6, bytes: 128 * 1_024, partEvents: 3, partBytes: 512 * 1_024, receiptGroup: 500)
    /// The catch-up's messages per ordinary room.
    static let messages = 3
    /// The other members of the joined room.
    static let joinMembers = 6
    /// The other members of the bootstrap room.
    static let bootstrapMembers = 4

    /// Answers `nil` with the skeleton, and the bootstrap chunks with the bootstrap room's members and every other
    /// room's creation state; the catch-up is answered once the skeleton is applied (`answerCatchUp(on:)`).
    func install(on server: ScriptedSyncServer) {
        install(on: server, extraRooms: 0)
    }

    /// Answers as `install(on:)`, with `extraRooms` more ordinary rooms in the skeleton that the catch-up never names.
    func install(on server: ScriptedSyncServer, extraRooms: Int) {
        let me = LocalEngine.me.rawValue
        let others = (0..<extraRooms).map { "!other\($0):example.org" }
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

    /// The events of the catch-up: the ordinary rooms' messages, and the joined room's state and message.
    var responseEvents: Int64 {
        let joinState = SyntheticSync.baseState(room: bigJoin, creator: LocalEngine.me.rawValue, encrypted: true).count + Self.joinMembers + 1
        return Int64(rooms.count * Self.messages + joinState + 1)
    }

    /// Answers `s1` with the catch-up.
    func answerCatchUp(on server: ScriptedSyncServer) {
        server.answer(since: "s1", with: .body(catchUp()))
    }

    /// The `s1` response: the ordinary rooms' messages, limited, and the encrypted join.
    func catchUp() -> [UInt8] {
        let me = LocalEngine.me.rawValue
        let catchUpRooms = rooms.map { room in
            SyntheticSync.room(
                room, state: [],
                timeline: (0..<Self.messages).map { SyntheticSync.message("$e\($0)_\(room)", sender: me, body: "catch-up \($0)", ts: 3_000 + $0) }, limited: true)
        }
        let joinState =
            SyntheticSync.baseState(room: bigJoin, creator: me, encrypted: true) + SyntheticSync.members(of: bigJoin, count: Self.joinMembers)
            + [SyntheticSync.ownJoin(of: bigJoin, user: me)]
        let join = SyntheticSync.room(bigJoin, state: joinState, timeline: [SyntheticSync.message("$joined", sender: me, body: "joined")])
        return SyntheticSync.response(nextBatch: "s2", joined: catchUpRooms + [join])
    }
}

/// Records the indices of the units an engine committed, in order.
private final class CommittedUnits: SyncObserver {
    /// The indices.
    private let committed = Mutex<[Int]>([])

    /// An empty record.
    init() {}

    /// The indices so far.
    var indices: [Int] {
        committed.withLock { $0 }
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Records a committed unit's index.
    func progressed(_ progress: SyncProgress) {
        guard case .segmentCommitted(let index, _) = progress else {
            return
        }
        committed.withLock { $0.append(index) }
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}
}
