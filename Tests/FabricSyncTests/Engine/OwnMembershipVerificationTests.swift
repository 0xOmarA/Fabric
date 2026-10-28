import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The targeted read that settles an own-membership mismatch (DC 9.1, 6.10; C49): a section that contradicts the stored
/// own membership without an own member event changes nothing until the user's own member event is read back, and then
/// the read decides. The engine reads it before the room's transaction (BB CR-W13-4), so the transition commits with
/// the batch's timeline; a read that fails leaves the mismatch to `sync.verifyOwnMembership`. The `lazy-everywhere`
/// sweep of PLAN W13.1 found the read missing (a room joined on another device stayed an invite for good), then found
/// it too late: read back after the batch was placed, the join's notification horizon sat above the batch's gap
/// (PN-S6c).
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct OwnMembershipVerificationTests {
    /// The room is an invite; the next batch lists it under `join`, limited, with Bob's messages and no member event of
    /// the user. The engine reads the user's member event before the batch's transaction: the batch itself joins the
    /// room, in the commit that places its messages, and no verification intent is queued.
    @Test func joinSectionAfterInviteWithoutOwnEventIsReadBackBeforeTheBatchCommits() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.lazyJoin(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        local.server.answerMemberState(#"{"membership":"join"}"#)
        let room = Self.room

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let afterBatch = try await local.read { snapshot throws(StoreFailure) in try Self.meta(of: room, in: snapshot) }
        let queued = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationIntentsQuery.live, NoBindings()).first }
        let commits = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(JoinCommitQuery.ofMessage, Parameters("$lazy-0", room)).first }

        // Assert
        #expect(afterBatch?.own == OwnMembership.joined.rawValue)
        #expect(queued == 0)
        #expect(local.server.memberStateRequests == 1)
        #expect(commits.map { $0.placed == $0.membership } == true, "\(String(describing: commits))")
    }

    /// The same batch while the read fails (the server cannot answer it): the room stays invited and the mismatch
    /// queues the verification, whose read then joins it.
    @Test func failedReadBackLeavesTheMismatchToTheVerification() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.lazyJoin(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let room = Self.room
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let beforeRead = try await local.read { snapshot throws(StoreFailure) in try Self.meta(of: room, in: snapshot) }
        let queued = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationIntentsQuery.live, NoBindings()).first }
        local.server.answerMemberState(#"{"membership":"join"}"#)

        // Act
        try await Self.runIntents(local) { snapshot throws(StoreFailure) in try Self.meta(of: room, in: snapshot)?.own == OwnMembership.joined.rawValue }
        let afterRead = try await local.read { snapshot throws(StoreFailure) in try Self.meta(of: room, in: snapshot) }

        // Assert
        #expect(beforeRead?.own == OwnMembership.invited.rawValue)
        #expect(queued == 1)
        #expect(afterRead?.own == OwnMembership.joined.rawValue)
        #expect(afterRead?.live == Self.sealed)
        #expect(local.server.memberStateRequests == 2)
    }

    /// The room is joined; a batch lists it under `leave` without the user's leave event. The read before the batch's
    /// transaction answers 404 (no member state the user may read): the batch leaves the room, and nothing is queued.
    @Test func leaveSectionWithoutOwnEventReadAsNotFoundLeaves() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = SyntheticSync.baseState(room: Self.room, creator: Self.bob, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: Self.me)]
        local.server.answer(
            since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: [])])))
        local.server.answer(since: "s1", with: .body(Self.bareLeave(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        local.server.answerMemberState(nil)
        let room = Self.room

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let afterBatch = try await local.read { snapshot throws(StoreFailure) in try Self.meta(of: room, in: snapshot) }
        let queued = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(VerificationIntentsQuery.live, NoBindings()).first }

        // Assert
        #expect(afterBatch?.own == OwnMembership.left.rawValue)
        #expect(queued == 0)
        #expect(local.server.memberStateRequests == 1)
    }

    /// The mismatch queues the read while the room is invited (the read before the batch failed); before the intent
    /// runs, the stream delivers the user's own leave (the invite was rejected elsewhere). The intent's read, answered
    /// with an older `join`, changes nothing: the stream's own member event decided, and the read applies only while the
    /// room still holds what the mismatch saw.
    @Test func readNeverOverwritesAMembershipTheStreamChangedMeanwhile() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.lazyJoin(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(Self.ownLeave(nextBatch: "s3")))
        local.server.answer(since: "s3", with: .body(SyntheticSync.response(nextBatch: "s3")))
        let room = Self.room
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s3" }
        local.server.answerMemberState(#"{"membership":"join"}"#)

        // Act
        try await Self.runIntents(local) { snapshot throws(StoreFailure) in try snapshot.query(VerificationIntentsQuery.live, NoBindings()).first == 0 }
        let afterRead = try await local.read { snapshot throws(StoreFailure) in try Self.meta(of: room, in: snapshot) }

        // Assert
        #expect(local.server.memberStateRequests == 2)
        #expect(afterRead?.own == OwnMembership.left.rawValue)
    }

    /// The room.
    private static let room = "!lazyjoin:example.org"
    /// The account's user.
    private static let me = LocalEngine.me.rawValue
    /// The inviter.
    private static let bob = "@bob:example.org"
    /// `LiveState.sealed`.
    private static let sealed: Int64 = 1

    /// A first response that holds the room as an invite from Bob.
    private static func invite(nextBatch: String) -> [UInt8] {
        let own = #"{"type":"m.room.member","state_key":"\#(me)","sender":"\#(bob)","content":{"membership":"invite"}}"#
        let create = #"{"type":"m.room.create","state_key":"","sender":"\#(bob)","content":{"room_version":"11"}}"#
        return Array(#"{"next_batch":"\#(nextBatch)","rooms":{"invite":{"\#(room)":{"invite_state":{"events":[\#(own),\#(create)]}}}}}"#.utf8)
    }

    /// The room under `join`, limited, with Bob's messages and the state a lazy server sends: Bob's member event and the
    /// room's other state, no member event of the user.
    private static func lazyJoin(nextBatch: String) -> [UInt8] {
        let bobJoin = SyntheticSync.state("$bob-join", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#)
        let timeline = (0..<3).map { SyntheticSync.message("$lazy-\($0)", sender: bob, body: "lazy \($0)") }
        let state = SyntheticSync.baseState(room: room, creator: bob, encrypted: false) + [bobJoin]
        return SyntheticSync.response(nextBatch: nextBatch, joined: [SyntheticSync.room(room, state: state, timeline: timeline, limited: true)])
    }

    /// The room under `leave` with no event at all.
    private static func bareLeave(nextBatch: String) -> [UInt8] {
        Array(#"{"next_batch":"\#(nextBatch)","rooms":{"leave":{"\#(room)":{"timeline":{"events":[]}}}}}"#.utf8)
    }

    /// The room under `leave` with the user's own leave event in its timeline.
    private static func ownLeave(nextBatch: String) -> [UInt8] {
        let leave = SyntheticSync.state("$own-leave", type: "m.room.member", key: me, sender: me, content: #"{"membership":"leave"}"#)
        return Array(#"{"next_batch":"\#(nextBatch)","rooms":{"leave":{"\#(room)":{"timeline":{"events":[\#(leave)]}}}}}"#.utf8)
    }

    /// Runs the intent engine over the local store until `condition` holds.
    private static func runIntents(
        _ local: LocalEngine, until condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws {
        let engine = IntentEngine(writer: local.writer, readers: local.readers, feed: local.feed, kinds: local.kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(30)
        while try await !local.read(condition) {
            guard ContinuousClock.now < deadline else {
                Issue.record("the intents did not reach the condition")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        _ = await task.result
    }

    /// The room's own membership and live state codes.
    private static func meta(of room: String, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> OwnRow? {
        try snapshot.query(OwnRowQuery.ofRoom, room).first
    }

    /// The stored streaming token, or none.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}

/// A room's own membership and live state codes.
private struct OwnRow: Sendable, SQLRowDecodable {
    /// `room_meta.own_membership`.
    let own: Int64
    /// `room_meta.live_state`.
    let live: Int64

    /// Decodes `own_membership, live_state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        own = try row.int64(0)
        live = try row.int64(1)
    }
}

/// Reads a room's own membership and live state.
private enum OwnRowQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The codes.
    typealias Row = OwnRow

    /// The SQL.
    var sql: StaticString {
        "SELECT m.own_membership, m.live_state FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the live `sync.verifyOwnMembership` intents.
private enum VerificationIntentsQuery: StoreQuery {
    /// Every live one.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.verifyOwnMembership' AND state IN (1, 2, 3)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The commit that placed a message and the commit that last wrote its room's own membership.
private struct JoinCommits: Sendable, SQLRowDecodable {
    /// `timeline_item.inserted_commit` of the message.
    let placed: Int64
    /// `room_meta.member_coverage_commit`, which a join's coverage reset writes in the join's commit.
    let membership: Int64

    /// Decodes `placed, membership`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        placed = try row.int64(0)
        membership = try row.int64(1)
    }
}

/// Reads the commits of `JoinCommits`.
private enum JoinCommitQuery: StoreQuery {
    /// By message and room ID.
    case ofMessage

    /// The message's event ID and the room ID.
    typealias Bindings = Parameters<String, String>
    /// The commits.
    typealias Row = JoinCommits

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.inserted_commit, m.member_coverage_commit FROM event_ref AS e JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
        JOIN room_ref AS r ON r.room_id = ?2 JOIN room_meta AS m ON m.room_nid = r.room_nid WHERE e.event_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
