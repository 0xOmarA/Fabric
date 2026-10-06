import CryptoKit
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// BB-A22, single-process variant (R1-P3, R2-PERFORMANCE-01, C20). Its scope is weaker than the system test of
/// W10.3, which needs the agent role, the watchdog, the ledger and the poster: here one runtime applies, through the
/// scripted server, a skeleton of 1,505 rooms, a catch-up of 1,500 rooms of 20 events each plus the join of a
/// 40,000-member encrypted room, and a bootstrap of five 5,000-member encrypted rooms. Every transaction stays under
/// the 200 ms segment target (a release budget: this suite runs with `scripts/test.sh bench`, alone), and a store whose
/// catch-up was killed after unit 7 (the engine stopped at that unit boundary as a terminating process does, and a new
/// engine requested the response again from the same `since`) ends equal to a store that applied it uninterrupted. The
/// bodies are synthetic: a weaker oracle for server behaviour, exact for Fabric's bounds.
@Suite(.scratchDirectory)
struct SyncEngineCatchUpBudgetTests {
    /// Every unit of the skeleton, the catch-up and the bootstrap commits in under 200 ms, and the interrupted store
    /// equals the reference.
    @Test(.timeLimit(.minutes(30)))
    func largeCatchUpAppliesInBoundedSegmentsAndResumesAfterKillInOneProcess() async throws {
        // Arrange
        let script = CatchUpScript()
        let reference = try await LocalEngine.make()
        let interrupted = try await LocalEngine.make()
        script.install(on: reference.server)
        script.install(on: interrupted.server)
        let timings = TransactionTimes()

        // Act
        try await reference.sync(observer: timings) { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s2" }
        _ = try await BootstrapJob(parts: reference.parts(observer: timings), stop: SyncStopSwitch()).drain()
        try await interrupted.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        let fired = try await CatchUpScript.interruptedCatchUp(interrupted, unit: 7)
        _ = try await BootstrapJob(parts: interrupted.parts(), stop: SyncStopSwitch()).drain()
        let expected = try await reference.read { snapshot throws(StoreFailure) in try CatchUpDigest.of(snapshot) }
        let actual = try await interrupted.read { snapshot throws(StoreFailure) in try CatchUpDigest.of(snapshot) }

        // Assert
        #expect(fired)
        #expect(actual == expected)
        #expect(expected.timelineEvents >= 30_000)
        #expect(expected.trackedUsers >= 40_000)
        #expect(timings.count >= 60)
        #expect(timings.longest < .milliseconds(200))
    }
}

/// The scripted server's responses of the budget test.
struct CatchUpScript {
    /// The 1,500 ordinary rooms.
    let rooms = (0..<1_500).map { "!r\($0):example.org" }
    /// The 40,000-member room joined during the catch-up.
    let bigJoin = "!join:example.org"
    /// The five 5,000-member rooms the bootstrap fetches.
    let bootstrapRooms = (0..<5).map { "!boot\($0):example.org" }

    /// Answers by position: the skeleton, the catch-up, then an empty response; and bootstrap chunks: the five large
    /// rooms with their 5,000 members, every other room with its creation state.
    func install(on server: ScriptedSyncServer) {
        let me = LocalEngine.me.rawValue
        let skeletonRooms = (rooms + bootstrapRooms).map { room in
            SyntheticSync.room(
                room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: bootstrapRooms.contains(room)) + [SyntheticSync.ownJoin(of: room, user: me)],
                timeline: [SyntheticSync.message("$skeleton_\(room)", sender: me, body: "latest")])
        }
        let catchUpRooms = rooms.map { room in
            SyntheticSync.room(room, state: [], timeline: (0..<20).map { SyntheticSync.message("$e\($0)_\(room)", sender: me, body: "catch-up \($0)", ts: 3_000 + $0) }, limited: true)
        }
        let joinState =
            SyntheticSync.baseState(room: bigJoin, creator: me, encrypted: true) + SyntheticSync.members(of: bigJoin, count: 39_999)
            + [SyntheticSync.ownJoin(of: bigJoin, user: me)]
        let join = SyntheticSync.room(bigJoin, state: joinState, timeline: [SyntheticSync.message("$joined", sender: me, body: "joined")])
        server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: skeletonRooms)))
        server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: catchUpRooms + [join])))
        server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        for room in bootstrapRooms {
            let state = SyntheticSync.baseState(room: room, creator: me, encrypted: true) + SyntheticSync.members(of: room, count: 4_999) + [SyntheticSync.ownJoin(of: room, user: me)]
            server.answerChunk(of: room, with: SyntheticSync.room(room, state: state, timeline: []))
        }
        server.answerOtherChunks { room in
            SyntheticSync.room(room, state: SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: room, user: me)], timeline: [])
        }
    }

    /// The stored token's text.
    static func position(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }

    /// Applies the catch-up and kills it after unit `unit` committed: the observer requests `terminating` from inside
    /// the engine's report of that unit, so the engine stops at the next unit boundary as a killed process would
    /// (crash points act only in debug builds, and this suite runs in release). A new engine then resumes from the
    /// stored position. Returns whether the kill landed inside the response, with the stored position still `s1`.
    static func interruptedCatchUp(_ local: LocalEngine, unit: Int) async throws -> Bool {
        let stop = SyncStopSwitch()
        let killer = KillAfterUnit(unit: unit, stop: stop)
        let engine = SyncEngine(parts: local.parts(observer: killer), stop: stop)
        _ = try await engine.run()
        let stopped = try await local.read { snapshot throws(StoreFailure) in try position(snapshot) }
        try await local.sync { snapshot throws(StoreFailure) in try position(snapshot) == "s2" }
        return killer.fired && stopped == "s1"
    }
}

/// What the two stores are compared on: counts of every table the batch writes and a digest of every room's order.
struct CatchUpDigest: Sendable, Equatable {
    /// Events stored.
    let events: Int64
    /// Events placed in a timeline.
    let timelineEvents: Int64
    /// State keys.
    let stateKeys: Int64
    /// Indexed members.
    let members: Int64
    /// Users EI tracks.
    let trackedUsers: Int64
    /// Summaries.
    let summaries: Int64
    /// SHA-256 over every room's events in order.
    let order: [UInt8]
    /// The stored position.
    let position: String?

    /// The digest of `snapshot`.
    static func of(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CatchUpDigest {
        let counts = try snapshot.query(CatchUpCounts.all, NoBindings()).first ?? CatchUpCountRow.empty
        let order = try snapshot.query(CatchUpOrder.all, NoBindings()).joined(separator: "\n")
        return CatchUpDigest(
            events: counts.events, timelineEvents: counts.timeline, stateKeys: counts.state, members: counts.members, trackedUsers: counts.tracked,
            summaries: counts.summaries, order: Array(SHA256.hash(data: Data(order.utf8))), position: try CatchUpScript.position(snapshot))
    }
}

/// The table counts.
struct CatchUpCountRow: Sendable, SQLRowDecodable {
    /// `event`.
    let events: Int64
    /// `timeline_item` events.
    let timeline: Int64
    /// `room_state`.
    let state: Int64
    /// `room_member`.
    let members: Int64
    /// `tracked_user`.
    let tracked: Int64
    /// `room_summary`.
    let summaries: Int64

    /// No rows.
    static let empty = CatchUpCountRow(events: 0, timeline: 0, state: 0, members: 0, tracked: 0, summaries: 0)

    /// A row from its parts.
    init(events: Int64, timeline: Int64, state: Int64, members: Int64, tracked: Int64, summaries: Int64) {
        self.events = events
        self.timeline = timeline
        self.state = state
        self.members = members
        self.tracked = tracked
        self.summaries = summaries
    }

    /// Decodes the six counts.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        events = try row.int64(0)
        timeline = try row.int64(1)
        state = try row.int64(2)
        members = try row.int64(3)
        tracked = try row.int64(4)
        summaries = try row.int64(5)
    }
}

/// The table counts query.
enum CatchUpCounts: StoreQuery {
    /// One row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The counts.
    typealias Row = CatchUpCountRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT (SELECT COUNT(*) FROM event), (SELECT COUNT(*) FROM timeline_item WHERE kind = 1), (SELECT COUNT(*) FROM room_state),
               (SELECT COUNT(*) FROM room_member), (SELECT COUNT(*) FROM tracked_user), (SELECT COUNT(*) FROM room_summary)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Every room's events in order, as `room event` lines.
enum CatchUpOrder: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One line.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id || ' ' || er.event_id FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        JOIN room_ref AS r ON r.room_nid = ts.room_nid JOIN event_ref AS er ON er.event_nid = ti.event_nid
        WHERE ti.kind = 1 ORDER BY r.room_id, ts.role, ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records every unit's transaction time.
final class TransactionTimes: SyncObserver {
    /// The times.
    private let times = Mutex<[Duration]>([])

    /// An empty record.
    init() {}

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Records a committed unit's time.
    func progressed(_ progress: SyncProgress) {
        guard case .segmentCommitted(_, let transaction) = progress else {
            return
        }
        times.withLock { $0.append(transaction) }
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}

    /// The number of units.
    var count: Int {
        times.withLock { $0.count }
    }

    /// The longest transaction.
    var longest: Duration {
        times.withLock { $0.max() ?? .zero }
    }
}

/// Kills a catch-up after one unit: requests `terminating` when the unit's commit is reported.
final class KillAfterUnit: SyncObserver {
    /// The unit after which the engine stops.
    private let unit: Int
    /// The engine's stop.
    private let stop: SyncStopSwitch
    /// Whether the unit was reported.
    private let seen = Mutex(false)

    /// A killer of the response being applied after `unit`.
    init(unit: Int, stop: SyncStopSwitch) {
        self.unit = unit
        self.stop = stop
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Requests the stop when `unit` of a response with more units than that committed.
    func progressed(_ progress: SyncProgress) {
        guard case .segmentCommitted(let index, _) = progress, index == unit else {
            return
        }
        seen.withLock { $0 = true }
        stop.request(.terminating)
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}

    /// Whether the kill was requested.
    var fired: Bool {
        seen.withLock { $0 }
    }
}
