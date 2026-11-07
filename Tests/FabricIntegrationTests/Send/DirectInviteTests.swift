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

/// A direct invite stays direct once accepted (DC 9.5; spec "Direct Messaging": the invitee's client records the
/// room in `m.direct` too): nio invites Alice with `is_direct`, Fabric accepts it, lists the room under the inviter in
/// `m.direct` on tuwunel, its summary stays direct, and the lookup half of `openDM(inviter)` finds the room instead of
/// creating a second chat. The invite another client of Alice's accepts is FabricSyncTests'
/// `DirectInviteJoinFromSyncTests`, on scripted answers.
@Suite(.scratchDirectory)
struct DirectInviteTests {
    /// Fabric accepts the direct invite through `sync.membership`; the join's recording queues the `m.direct` edit. The
    /// engines run with sync off, and every wait reads the store at the owner's commits for an arrival or a settlement,
    /// so it fails at idle when that never comes: the join settles on the membership its record applied, the edit
    /// settles on its own read-back, and only then does one sync pass (`SendRun.syncPass(_:)`) bring the listing, so a
    /// join that queued no edit fails the listing's wait at once.
    @Test
    func acceptingDirectInviteListsTheRoomUnderTheInviter() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await bob.createDirectRoom(inviting: fixture.alice)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            let invited = try await owner.awaitDirectInvite(room)

            // Act
            let found = try await owner.running(sync: .off) { run in
                let join = try await owner.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
                let joined = try await owner.settled(join, "the join settles")
                try #require(joined == .gone)
                return try await owner.awaitListedDirect(room, with: bob.account.userID, run: run)
            }
            let directness = try await owner.read { snapshot throws(StoreFailure) in try DirectProbes.directness(of: room, snapshot) }
            await owner.release()
            let direct = try await fixture.accountData("m.direct")
            await bob.stop()

            // Assert
            #expect(invited == DirectProbes.direct)
            #expect(direct[bob.account.userID.rawValue] == [.string(room.rawValue)])
            #expect(directness == DirectProbes.direct)
            #expect(found == .existing(room))
        }
    }
}

/// Direct-chat reads of Alice's store.
enum DirectProbes {
    /// `room_summary.directness` of a direct room.
    static let direct: Int64 = 2

    /// The room's summary directness code.
    static func directness(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(DirectnessProbe.ofRoom, room.rawValue).first
    }

    /// Whether a synced `m.direct` entry lists `room`.
    static func listed(_ room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        !(try snapshot.query(DirectEntryProbe.forRoom, room.rawValue)).isEmpty
    }
}

/// One room's summary directness.
private enum DirectnessProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The directness code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT s.directness FROM room_summary AS s JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The synced `m.direct` entries naming a room.
private enum DirectEntryProbe: StoreQuery {
    /// By room ID text.
    case forRoom

    /// The room ID text.
    typealias Bindings = String
    /// The entry's user key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT user_key FROM direct_entry WHERE room_key = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Waiting for a direct invite and its listing.
extension SendOwner {
    /// Syncs once with sync off (`SendRun.syncPass(_:)`), reads until Alice's invite to `room` is stored, which fails at
    /// idle when the pass did not store it, and returns the room's summary directness then.
    func awaitDirectInvite(_ room: RoomId) async throws -> Int64? {
        try await running(sync: .off) { run in
            try await run.syncPass("sync brings the direct invite")
            _ = try await untilCommitted("the direct invite is stored") { snapshot throws(StoreFailure) -> Bool? in
                try EngineProbes.ownMembership(of: room, snapshot) == OwnMembership.invited.rawValue ? true : nil
            }
        }
        return try await read { snapshot throws(StoreFailure) in try DirectProbes.directness(of: room, snapshot) }
    }

    /// Waits in `run`, a scope with sync off, until no `m.direct` edit is live (the edit's `PUT` and read-back done),
    /// syncs once (`SendRun.syncPass(_:)`) and waits until the synced `m.direct` lists `room`, then returns what the
    /// lookup half of `openDM` finds for `inviter`, the room's other member (a lazy server may never send the inviter's
    /// member event, so the lookup is asked for the inviter by ID rather than for a stored member). Each wait fails at
    /// idle: an edit that never settles, or a listing the pass did not bring (no edit was queued, or its write never
    /// reached the server), ends the test at once.
    func awaitListedDirect(_ room: RoomId, with inviter: UserId, run: SendRun) async throws -> DirectRoomLookup {
        _ = try await untilCommitted("no m.direct edit is live") { snapshot throws(StoreFailure) -> Bool? in
            try snapshot.query(LiveIntentsOfKind.live, "sync.sharedDocumentEdit%").isEmpty ? true : nil
        }
        try await run.syncPass("sync brings the m.direct listing")
        _ = try await untilCommitted("m.direct lists the room") { snapshot throws(StoreFailure) -> Bool? in
            try DirectProbes.listed(room, snapshot) ? true : nil
        }
        let me = fixture.alice
        return try await read { snapshot throws(StoreFailure) in
            try DirectRooms.existing(with: inviter, account: me, presence: .joinedOrInvited, in: snapshot)
        }
    }
}

/// Direct chats a nio peer starts.
extension NioPeer {
    /// Creates an encrypted direct chat inviting `user` with `is_direct` (spec "Direct Messaging").
    func createDirectRoom(inviting user: UserId) async throws -> RoomId {
        let result = try await peer.send(
            "create_room", ["name": "Direct", "encrypted": true, "is_direct": true, "invite": [.string(user.rawValue)]])
        return try result.decode(RoomId.self, at: "room_id")
    }
}

/// Alice's account data read straight from the server.
extension EngineFixture {
    /// Alice's global account data of `type` as the server holds it.
    func accountData(_ type: String) async throws -> [String: [JSONValue]] {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(alice.rawValue)/account_data/\(type)"), as: net.alice
        ).requiring(status: 200..<300, path: "account_data")
        var entries: [String: [JSONValue]] = [:]
        for member in try response.document().root.members() {
            entries[member.key.rawValue] = try member.value.elements().map { try $0.value() }
        }
        return entries
    }
}
