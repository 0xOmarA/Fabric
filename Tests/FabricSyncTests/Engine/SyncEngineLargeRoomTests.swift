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
