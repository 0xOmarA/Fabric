import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The membership intents tuwunel serves that no other suite submits (DC 9.1, 9.2, 12.1; ES 4.1: leaving.yaml,
/// banning.yaml, knocking.yaml): leave and forget, ban and unban, and knock, each through `sync.membership` on the real
/// engine, with tuwunel's member events and sync as the oracle and the fault proxy scripting refusals. The engines run
/// on the fixture's clocks, which the tests never move, so an intent is confirmed by what the store shows (sync's
/// member event, or the user's own membership its record applied), never by an observation deadline. Every test runs
/// with sync off, so each wait reads a settlement and fails at idle when it never comes; the ban test syncs once at a
/// fixed point (`SendRun.syncPass(_:)`) after each request was answered.
@Suite(.scratchDirectory)
struct MembershipActionTests {
    /// A forget of a room Alice is still joined to is refused by tuwunel, stays failed and schedules nothing; in
    /// another room `leave` applies Alice's `left` membership and tuwunel's member event states `leave`, then
    /// `forget` succeeds, tuwunel stops listing the room in a sync that includes left rooms, and the room waits for
    /// the compaction job's deletion.
    @Test
    func leavingBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.createRoom(name: "Leaving", encrypted: false, invite: [bob.account.userID])
            let kept = try await fixture.createRoom(name: "Kept", encrypted: false, invite: [bob.account.userID])
            try await bob.join(room)
            try await bob.join(kept)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room, kept)
            let lane = Lane.serial(.room(room))
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcomes = try await owner.running(sync: .off) { _ in
                let early = try await owner.submit(MembershipCommand(room: kept, action: .forget), lane: .serial(.room(kept)))
                let refused = try await owner.settled(early, "the forget of a joined room settles")
                let scheduledWhileJoined = try await owner.read { snapshot throws(StoreFailure) in try MembershipProbes.forgotten(snapshot) }
                let leave = try await owner.submit(MembershipCommand(room: room, action: .leave), lane: lane)
                let left = try await owner.settled(leave, "the leave settles")
                let ownAfterLeave = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) }
                let listedAfterLeave = try await fixture.leftRoomsInSync()
                let forget = try await owner.submit(MembershipCommand(room: room, action: .forget), lane: lane)
                let forgotten = try await owner.settled(forget, "the forget settles")
                let scheduled = try await owner.read { snapshot throws(StoreFailure) in try MembershipProbes.forgotten(snapshot) }
                return LeaveOutcomes(
                    refused: refused, scheduledWhileJoined: scheduledWhileJoined, left: left, ownAfterLeave: ownAfterLeave,
                    listedAfterLeave: listedAfterLeave, forgotten: forgotten, scheduled: scheduled)
            }
            await owner.release()
            let serverMembership = try await fixture.membership(of: fixture.alice, in: room, as: bob.account)
            let listedAfterForget = try await fixture.leftRoomsInSync()
            let requests = try await fixture.net.proxy.log().filter { $0.method == "POST" && ($0.path.hasSuffix("/leave") || $0.path.hasSuffix("/forget")) }

            // Assert
            #expect(outcomes.refused == .failed)
            #expect(outcomes.scheduledWhileJoined.isEmpty)
            #expect(outcomes.left == .gone)
            #expect(outcomes.ownAfterLeave == OwnMembership.left.rawValue)
            #expect(serverMembership == "leave")
            #expect(outcomes.listedAfterLeave.contains(room.rawValue))
            #expect(outcomes.forgotten == .gone)
            #expect(outcomes.scheduled == [room.rawValue])
            #expect(!listedAfterForget.contains(room.rawValue))
            #expect(requests.map(\.path.lastPathComponent) == ["forget", "leave", "forget"])
            #expect(requests.first?.status.map { (400..<500).contains($0) } == true)
            #expect(requests.dropFirst().map(\.status) == [200, 200])
        }
    }

    /// Alice bans Bob through `sync.membership`: one `POST /ban` answered 200, sync stores Bob's `ban`, the intent is
    /// confirmed by the store showing it and never by reading the member event back (the observation deadline sleeps
    /// on clocks the test never moves), and tuwunel's member event states it; the unban that follows leaves both
    /// `leave`. The engines run with sync off: once each request was answered, one sync pass brings the member event,
    /// so a ban the store never shows, or one it shows that never confirms the intent, fails the waits at idle.
    @Test
    func banThenUnbanBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.createRoom(name: "Banning", encrypted: false, invite: [bob.account.userID])
            try await bob.join(room)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let lane = Lane.serial(.room(room))
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcomes = try await owner.running(sync: .off) { run in
                let ban = try await owner.submit(MembershipCommand(room: room, action: .ban(bob.account.userID), reason: .stated("spam")), lane: lane)
                try await owner.untilAnswered(ban, "the ban is answered")
                try await run.syncPass("sync brings Bob's ban")
                let banned = try await owner.settled(ban, "the ban settles")
                try #require(banned == .gone)
                let storedAfterBan = try await owner.storedMembership(of: bob.account.userID, in: room, becomes: .ban)
                let serverAfterBan = try await fixture.membership(of: bob.account.userID, in: room, as: fixture.net.alice)
                let unban = try await owner.submit(MembershipCommand(room: room, action: .unban(bob.account.userID)), lane: lane)
                try await owner.untilAnswered(unban, "the unban is answered")
                try await run.syncPass("sync brings Bob's unban")
                let unbanned = try await owner.settled(unban, "the unban settles")
                try #require(unbanned == .gone)
                let storedAfterUnban = try await owner.storedMembership(of: bob.account.userID, in: room, becomes: .leave)
                return BanOutcomes(
                    banned: banned, storedAfterBan: storedAfterBan, serverAfterBan: serverAfterBan, unbanned: unbanned, storedAfterUnban: storedAfterUnban)
            }
            await owner.release()
            let serverAfterUnban = try await fixture.membership(of: bob.account.userID, in: room, as: fixture.net.alice)
            let log = try await fixture.net.proxy.log()

            // Assert
            #expect(outcomes.banned == .gone)
            #expect(log.filter { $0.method == "POST" && $0.path.hasSuffix("/ban") }.map(\.status) == [200])
            #expect(outcomes.storedAfterBan == Membership.ban.rawValue)
            #expect(outcomes.serverAfterBan == "ban")
            #expect(outcomes.unbanned == .gone)
            #expect(log.filter { $0.method == "POST" && $0.path.hasSuffix("/unban") }.map(\.status) == [200])
            #expect(outcomes.storedAfterUnban == Membership.leave.rawValue)
            #expect(serverAfterUnban == "leave")
            #expect(log.filter { $0.method == "GET" && $0.path.contains("/state/m.room.member/") }.isEmpty)
        }
    }

    /// Alice knocks on a room Bob created with the `knock` join rule, with no sync running: tuwunel accepts, the store
    /// shows Alice's own membership `knocked` as soon as the server answered, and the intent is confirmed by that
    /// stored membership, never by the observation deadline's read-back of the member event (Alice's user is not
    /// interned in a store that never synced the room); Bob sees her `knock`.
    @Test
    func knockOnAKnockRoomIsAppliedAndConfirmed() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.knockRoom(by: bob.account)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                let knock = try await owner.submit(MembershipCommand(room: room, action: .knock(via: []), reason: .stated("let me in")), lane: .serial(.room(room)))
                return try await owner.settled(knock, "the knock settles")
            }
            let own = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) }
            await owner.release()
            let server = try await fixture.membership(of: fixture.alice, in: room, as: bob.account)
            let log = try await fixture.net.proxy.log()

            // Assert
            #expect(outcome == .gone)
            #expect(own == OwnMembership.knocked.rawValue)
            #expect(server == "knock")
            #expect(log.filter { $0.method == "POST" && $0.path.contains("/knock/") }.map(\.status) == [200])
            #expect(log.filter { $0.method == "GET" && $0.path.contains("/state/m.room.member/") }.isEmpty)
        }
    }

    /// The same knock refused with `M_FORBIDDEN` by a scripted server: the member event read back does not state
    /// `knock`, so the refusal stands, the intent fails, and the store never shows Alice knocked.
    @Test
    func knockRefusedWithForbiddenFailsAndRecordsNothing() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await fixture.knockRoom(by: bob.account)
            await bob.stop()
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            _ = try await fixture.net.proxy.addRule(
                ProxyMatch(method: .post, path: "/knock/"),
                .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "injected"])), forward: .never))
            try await fixture.net.proxy.resetCounters()

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                let knock = try await owner.submit(MembershipCommand(room: room, action: .knock(via: [])), lane: .serial(.room(room)))
                return try await owner.settled(knock, "the knock settles")
            }
            let own = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) }
            await owner.release()
            let server = try await fixture.membership(of: fixture.alice, in: room, as: bob.account)
            let knocks = try await fixture.net.proxy.log().filter { $0.method == "POST" && $0.path.contains("/knock/") }

            // Assert
            #expect(outcome == .failed)
            #expect(own != OwnMembership.knocked.rawValue)
            #expect(server == nil)
            #expect(knocks.map(\.status) == [403])
        }
    }
}

/// What the leave-and-forget test read while its engines ran.
private struct LeaveOutcomes: Sendable {
    /// How the forget sent while joined settled.
    let refused: IntentSettlement
    /// The rooms waiting for deletion after it.
    let scheduledWhileJoined: [String]
    /// How the leave settled.
    let left: IntentSettlement
    /// Alice's own membership code after the leave.
    let ownAfterLeave: Int64?
    /// The left rooms tuwunel lists after the leave.
    let listedAfterLeave: Set<String>
    /// How the forget after the leave settled.
    let forgotten: IntentSettlement
    /// The rooms waiting for deletion after it.
    let scheduled: [String]
}

/// What the ban test read while its engines ran.
private struct BanOutcomes: Sendable {
    /// How the ban settled.
    let banned: IntentSettlement
    /// Bob's stored membership code after it.
    let storedAfterBan: Int64?
    /// Bob's membership on the server after it.
    let serverAfterBan: String?
    /// How the unban settled.
    let unbanned: IntentSettlement
    /// Bob's stored membership code after it.
    let storedAfterUnban: Int64?
}

/// Membership reads of Alice's store.
enum MembershipProbes {
    /// The rooms the compaction job holds for deletion (DC 16 "Forgotten rooms").
    static func forgotten(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [String] {
        try JobMarks.next(job: CompactionJob.name, limit: 10, in: snapshot).compactMap { String(validating: $0.item, as: UTF8.self) }
    }

    /// `user`'s stored `room_member.membership` code in `room`.
    static func membership(of user: UserId, in room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(MemberCodeProbe.ofMember, Parameters(room.rawValue, user.rawValue)).first
    }
}

/// Waiting for another member's stored membership.
extension SendOwner {
    /// `user`'s stored membership code in `room` once it is `membership`, which only sync writes for another member,
    /// read at the owner's commits. A test reads it with sync off after a sync pass (`SendRun.syncPass(_:)`), so a
    /// membership the pass did not store fails the wait at idle.
    func storedMembership(of user: UserId, in room: RoomId, becomes membership: Membership) async throws -> Int64? {
        try await untilCommitted("the store shows \(user.rawValue) with membership \(membership)") { snapshot throws(StoreFailure) -> Int64? in
            let stored = try MembershipProbes.membership(of: user, in: room, snapshot)
            return stored == membership.rawValue ? stored : nil
        }
    }
}

/// One member's stored membership code by room ID and user ID.
private enum MemberCodeProbe: StoreQuery {
    /// By room and user.
    case ofMember

    /// The room ID and the user ID.
    typealias Bindings = Parameters<String, String>
    /// The membership code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.membership FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid JOIN user_ref AS u ON u.user_nid = m.user_nid
        WHERE r.room_id = ?1 AND u.user_id = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Server-side membership reads and rooms for the membership tests.
extension EngineFixture {
    /// `user`'s `m.room.member` membership in `room` as `viewer` reads it from tuwunel, or `nil` when there is none.
    func membership(of user: UserId, in room: RoomId, as viewer: TestAccount) async throws -> String? {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(user.rawValue)"), as: viewer)
        guard response.status != 404 else {
            return nil
        }
        return try response.requiring(status: 200..<300, path: "state").document().root.decode(String.self, at: "membership")
    }

    /// The rooms an initial sync that includes left rooms lists in `rooms.leave` for Alice; a forgotten room is not
    /// among them.
    func leftRoomsInSync() async throws -> Set<String> {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["filter": #"{"room":{"include_leave":true}}"#, "timeout": "0"]),
            as: net.alice
        ).requiring(status: 200..<300, path: "sync")
        guard let leave = try response.document().root["rooms"]?["leave"] else {
            return []
        }
        return Set(try leave.members().map(\.key.rawValue))
    }

    /// A public-directory-free room `creator` makes with the `knock` join rule.
    func knockRoom(by creator: TestAccount) async throws -> RoomId {
        let body: JSONValue = [
            "name": "Knocking", "initial_state": [["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "knock"]]],
        ]
        let response = try await net.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: creator)
            .requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }
}

/// The last path component of a logged request path.
extension String {
    /// The text after the last `/`.
    fileprivate var lastPathComponent: String {
        split(separator: "/").last.map(String.init) ?? self
    }
}
