import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Oversized rooms through the engine (backbone 2.1; DC 6.4 step 5a; EI 1.14; attacks R2-PERFORMANCE-01,
/// R3-PERFORMANCE-06). The bodies are synthetic (a weaker oracle for server behaviour, exact for Fabric's bounds):
/// no test server can produce a 40,000-member join on demand.
@Suite(.scratchDirectory)
struct SyncEngineLargeRoomTests {
    /// An incremental join of an encrypted room with 40,000 members (its block carries `m.room.create`, so it is a
    /// complete snapshot, D24) is applied in state parts: no transaction tracks more than 2,000 users, every member is
    /// tracked in the end, and the member list is complete with 40,000 joined members.
    @Test(.timeLimit(.minutes(10)))
    func encryptedJoinOf40000TracksMembersPartByPart() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let room = "!big:example.org"
        let me = LocalEngine.me.rawValue
        let state = SyntheticSync.baseState(room: room, creator: "@m0_big_example.org:example.org", encrypted: true)
            + SyntheticSync.members(of: room, count: 39_999) + [SyntheticSync.ownJoin(of: room, user: me)]
        local.server.enqueue([
            .body(SyntheticSync.response(nextBatch: "s1")),
            .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])])),
            .body(SyntheticSync.response(nextBatch: "s3")),
        ])
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        try await local.sync { snapshot throws(StoreFailure) in
            guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
                return false
            }
            return token.rawValue == "s2" || token.rawValue == "s3"
        }
        let records = subscription.drain()
        let roomId = try RoomId(room)
        let tracked = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalTrackedCount.all, NoBindings()).first ?? 0 }
        let joined = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalJoinedCount.ofRoom, roomId.rawValue).first ?? 0 }
        let coverage = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, roomId.rawValue).first }

        // Assert
        let trackedPerCommit = records.map { record in record.changes.scopes(of: .trust).filter { if case .user = $0 { true } else { false } }.count }
        let partCommits = records.filter { record in
            guard case .syncBatch(_, _, .partial, _) = record.origin else {
                return false
            }
            return record.changes.scopes(of: .trust).count > 0
        }
        #expect(trackedPerCommit.allSatisfy { $0 <= 2_000 })
        #expect(partCommits.count >= 20)
        #expect(tracked == 40_000)
        #expect(joined == 40_000)
        #expect(coverage == "2|2")
    }

    /// A room joined with a complete member list gets an incremental delta of 2,500 members, applied in state parts;
    /// the engine is killed after the first part committed (the list reads partial meanwhile) and a new engine requests
    /// the response again from the same `since`. The resumed store ends with the member coverage of a store that
    /// applied the delta uninterrupted: complete, since a delta's parts prove nothing new about coverage (DC 6.7).
    @Test(.timeLimit(.minutes(5)))
    func deltaKilledBetweenStatePartsResumesWithReferenceMemberCoverage() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let reference = try await LocalEngine.make()
        let interrupted = try await LocalEngine.make()
        script.install(on: reference.server)
        script.install(on: interrupted.server)

        // Act
        try await reference.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s3" }
        try await interrupted.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s2" }
        let killed = try await script.killAfterFirstPart(interrupted)
        try await interrupted.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s3" }
        let expected = try await script.coverage(reference)
        let actual = try await script.coverage(interrupted)

        // Assert
        #expect(killed == PartedDeltaKill(position: "s2", coverage: "1|2"))
        #expect(expected == "2|2")
        #expect(actual == expected)
    }

    /// The same kill after the first state part, but the response requested again from the same `since` now carries
    /// the room's delta whole (a server may answer a repeated request differently): the whole room's application
    /// still restores the member coverage the room had before the interrupted parts.
    @Test(.timeLimit(.minutes(5)))
    func deltaKilledBetweenStatePartsThenDeliveredWholeRestoresMemberCoverage() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let interrupted = try await LocalEngine.make()
        script.install(on: interrupted.server)

        // Act
        try await interrupted.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s2" }
        let killed = try await script.killAfterFirstPart(interrupted)
        interrupted.server.answer(since: "s2", with: .body(script.delta(members: 3)))
        try await interrupted.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s3" }
        let actual = try await script.coverage(interrupted)

        // Assert
        #expect(killed == PartedDeltaKill(position: "s2", coverage: "1|2"))
        #expect(actual == "2|2")
    }
}

/// The scripted responses of the parted-delta kill tests: an empty first response, the incremental join of an
/// encrypted room whose block carries `m.room.create` (complete member coverage, D24), then an incremental delta of
/// new members large enough to be applied in state parts.
struct PartedDeltaScript {
    /// The room.
    let room = "!parted:example.org"

    /// Answers by position: `s1` empty, `s2` the join, `s3` the 2,500-member delta, then empty responses.
    func install(on server: ScriptedSyncServer) {
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: room, creator: me, encrypted: true) + SyntheticSync.members(of: room, count: 10)
            + [SyntheticSync.ownJoin(of: room, user: me)]
        let join = SyntheticSync.room(room, state: state, timeline: [SyntheticSync.message("$joined_parted", sender: me, body: "joined")])
        server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [join])))
        server.answer(since: "s2", with: .body(delta(members: 2_500)))
        server.answer(since: "s3", with: .body(SyntheticSync.response(nextBatch: "s3")))
    }

    /// The `s2` to `s3` response: `members` new joined members as a state delta, with one message.
    func delta(members: Int) -> [UInt8] {
        let me = LocalEngine.me.rawValue
        let joined = (0..<members).map { index in
            let user = "@new\(index):example.org"
            return SyntheticSync.state("$new_\(index)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
        }
        let delta = SyntheticSync.room(room, state: joined, timeline: [SyntheticSync.message("$after_parted", sender: me, body: "after")])
        return SyntheticSync.response(nextBatch: "s3", joined: [delta])
    }

    /// Runs one engine over the delta and kills it after its unit 1 (the first state part) committed; returns the
    /// stored position and the room's coverage the kill left.
    func killAfterFirstPart(_ local: LocalEngine) async throws -> PartedDeltaKill {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(observer: KillAfterUnit(unit: 1, stop: stop)), stop: stop)
        _ = try await engine.run()
        let position = try await local.read { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) }
        return PartedDeltaKill(position: position, coverage: try await coverage(local))
    }

    /// The room's coverage codes, `member|state`.
    func coverage(_ local: LocalEngine) async throws -> String? {
        let roomId = try RoomId(room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, roomId.rawValue).first }
    }
}

/// What a kill between state parts left.
struct PartedDeltaKill: Sendable, Equatable {
    /// The stored token's text.
    let position: String?
    /// The room's coverage codes, `member|state`.
    let coverage: String?
}

/// EI's tracked users.
enum LocalTrackedCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM tracked_user" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A room's joined members.
enum LocalJoinedCount: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT COUNT(*) FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1 AND m.membership = 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's coverage codes, `member|state`.
enum LocalCoverage: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// `member|state`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT m.member_coverage || '|' || m.state_coverage FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
