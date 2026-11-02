import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// A member's departure that only a room's timeline carries (DC 6.10; EI 1.19, S5): tuwunel can answer a long poll the
/// leave woke with a `state_after` taken before it, which stays the room's state, so the member index keeps the member
/// joined and the delta writes no member change. The room's outbound session is marked retiring at that delta's commit
/// all the same, as for a leave the block carries, so a send prepared before it cannot encrypt after it with a session
/// the member who left holds: the retiring mark is the one state `encrypt` checks, so it refuses the prepared session and
/// the send prepares again, which waits for the room's refresh. A member read planned before the delta, answered at the
/// position before the leave, does not clear the mark.
///
/// The room is encrypted, its member list complete (its block carries the create event, D24), with Alice and the account
/// joined; the engine applies the stream's deltas through `RoomIngest` with EI's ingest. The room's outbound session is a
/// row of `outbound_megolm` written directly: this store has no `identity_binding` table (FabricAccount's) for
/// `OutboundMegolmStore.create` to advance the custody watermark in, and nothing here opens the sealed ratchet.
@Suite(.scratchDirectory)
struct LaggingDepartureSessionTests {
    /// The room.
    static let room = "!departure:example.org"
    /// The member who leaves.
    static let alice = "@alice:example.org"

    /// The delta to `s3` carries Alice's leave in its timeline and a `state_after` without it: Alice stays joined in the
    /// member index and the room's session is retiring; a member read planned before the delta and answered after it with
    /// Alice joined leaves it retiring.
    @Test func aLeaveOnlyTheTimelineCarriesRetiresTheRoomsSession() async throws {
        // Arrange
        let local = try await Self.joined()
        try await Self.storeSession(local)
        let early = try await Self.plannedMemberRead(local)
        let leave = SyntheticSync.state("$alice_left", type: "m.room.member", key: Self.alice, sender: Self.alice, content: #"{"membership":"leave"}"#)
        local.server.answer(
            since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [SyntheticSync.room(Self.room, state: [], timeline: [leave])])))

        // Act
        try await local.apply(through: "s3")
        let retirement = try await Self.retirement(local)
        let joined = try await Self.joinedMembers(local)
        try await Self.answer(early, local)
        let afterTheRead = try await Self.retirement(local)

        // Assert
        #expect(retirement == .retiring)
        #expect(joined == 2)
        #expect(afterTheRead == .retiring)
    }

    /// The delta to `s3` carries a guest's join in its timeline and a `state_after` without it: a join takes nobody out of
    /// the room's key recipients, so the session stays active (the share waits for the room's refresh instead, DC 6.10).
    @Test func aJoinOnlyTheTimelineCarriesKeepsTheRoomsSession() async throws {
        // Arrange
        let local = try await Self.joined()
        try await Self.storeSession(local)
        let guest = "@guest:example.org"
        let join = SyntheticSync.state("$guest_joined", type: "m.room.member", key: guest, sender: guest, content: #"{"membership":"join"}"#)
        local.server.answer(
            since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [SyntheticSync.room(Self.room, state: [], timeline: [join])])))

        // Act
        try await local.apply(through: "s3")
        let retirement = try await Self.retirement(local)
        let coverage = try await Self.coverage(local)

        // Assert
        #expect(retirement == .active)
        #expect(coverage == "1|3")
    }

    /// A store whose engine applied the join of the encrypted room at `s2`, Alice and the account joined.
    private static func joined() async throws -> LocalEngine {
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: room, creator: alice, encrypted: true)
            + [
                SyntheticSync.state("$alice_joined", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
                SyntheticSync.ownJoin(of: room, user: me),
            ]
        let joined = SyntheticSync.room(room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [joined])))
        try await local.apply(through: "s2")
        return local
    }

    /// Stores the room's outbound session as `prepareShares` leaves one for a send: active, no message encrypted.
    private static func storeSession(_ local: LocalEngine) async throws {
        let roomId = try RoomId(room)
        try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try txn.execute(DepartureSessionInsert.active, try txn.intern(roomId), effect: .bookkeeping)
        }
    }

    /// The room's session's retirement.
    private static func retirement(_ local: LocalEngine) async throws -> SessionRetirement? {
        let roomId = try RoomId(room)
        return try await local.read { snapshot throws(StoreFailure) -> SessionRetirement? in
            guard case .interned(let nid) = try snapshot.lookup(roomId), let code = try snapshot.query(DepartureSessionQuery.retirement, nid).first else {
                return nil
            }
            return SessionRetirement(rawValue: code)
        }
    }

    /// A send's member read of the room planned now: the room's epochs and the commit of the planning transaction.
    private static func plannedMemberRead(_ local: LocalEngine) async throws -> MemberFetch {
        let roomId = try RoomId(room)
        return try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) -> MemberFetch in
            guard let capture = try MemberCapture.read(try txn.intern(roomId), in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the room has no metadata"))
            }
            return MemberFetch(at: nil, issuedAt: try PendingCommit.read(in: txn), capture: capture)
        }
    }

    /// Records the answer of `fetch` as a send's `fetchMembers` step does: the room's members before the leave, Alice and
    /// the account joined.
    private static func answer(_ fetch: MemberFetch, _ local: LocalEngine) async throws {
        let roomId = try RoomId(room)
        let members = [
            SyntheticSync.state("$alice_joined", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
            SyntheticSync.ownJoin(of: room, user: LocalEngine.me.rawValue),
        ]
        let events = try members.map { json in
            ReceivedEvent(event: TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(roomId)))
        }
        try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
            try MemberListApply.apply(events, room: roomId, fetch: fetch, in: &txn)
        }
    }

    /// The joined members the store holds in the room.
    private static func joinedMembers(_ local: LocalEngine) async throws -> Int64 {
        let roomId = try RoomId(room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalJoinedCount.ofRoom, roomId.rawValue).first ?? 0 }
    }

    /// The room's coverage codes, `member|state`.
    private static func coverage(_ local: LocalEngine) async throws -> String? {
        let roomId = try RoomId(room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, roomId.rawValue).first }
    }
}

/// Writes a room's outbound session row with placeholder sealed columns, which nothing here opens.
private enum DepartureSessionInsert: StoreStatement {
    /// An active session with no message encrypted.
    case active

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO outbound_megolm
          (room_nid, session_id, state, initial_key, created_at, messages, rotation, retirement, shared_history, row_version)
        VALUES (?1, 'departure-session', x'00', x'00', 1700000000000, 0, x'00', 1, 0, 1)
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads a room's outbound session's retirement code.
private enum DepartureSessionQuery: StoreQuery {
    /// By room.
    case retirement

    /// The room.
    typealias Bindings = RoomNid
    /// `SessionRetirement`'s code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT retirement FROM outbound_megolm WHERE room_nid = ?1" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
