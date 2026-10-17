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
/// room in `m.direct` too): nio invites Alice with `is_direct`, and whether Fabric accepts it or another client of
/// Alice's does, Fabric lists the room under the inviter in `m.direct` on tuwunel, its summary stays direct, and the
/// lookup half of `openDM(inviter)` finds the room instead of creating a second chat.
@Suite(.scratchDirectory)
struct DirectInviteTests {
    /// Fabric accepts the direct invite through `sync.membership`; the join's recording queues the `m.direct` edit.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func acceptingDirectInviteListsTheRoomUnderTheInviter() async throws {
        try await EngineFixture.with(suite: "w71-dm-accept") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await bob.createDirectRoom(inviting: fixture.alice)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            let invited = try await owner.awaitDirectInvite(room)

            // Act
            let found = try await owner.running { _ in
                let join = try await owner.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
                _ = try await owner.settled(join, "the join settles", timeout: .seconds(90))
                return try await owner.awaitListedDirect(room, with: bob.account.userID)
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

    /// Another client of Alice's accepts the direct invite while Fabric syncs; the applier sees the join replace the
    /// invite and queues the same `m.direct` edit.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func directInviteAcceptedElsewhereIsListedFromSync() async throws {
        try await EngineFixture.with(suite: "w71-dm-elsewhere") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let room = try await bob.createDirectRoom(inviting: fixture.alice)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            let invited = try await owner.awaitDirectInvite(room)

            // Act
            let found = try await owner.running { _ in
                try await fixture.join(room)
                return try await owner.awaitListedDirect(room, with: bob.account.userID)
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
    /// Syncs until Alice's invite to `room` is stored and returns the room's summary directness then.
    func awaitDirectInvite(_ room: RoomId) async throws -> Int64? {
        try await running { _ in
            try await eventually("the direct invite is stored", timeout: .seconds(60)) {
                try await read { snapshot throws(StoreFailure) in try EngineProbes.ownMembership(of: room, snapshot) == OwnMembership.invited.rawValue }
            }
        }
        return try await read { snapshot throws(StoreFailure) in try DirectProbes.directness(of: room, snapshot) }
    }

    /// Waits, while the engines run, until no `m.direct` edit is live and the synced `m.direct` lists `room`, then
    /// returns what the lookup half of `openDM` finds for `inviter`, the room's other member (a lazy server may never
    /// send the inviter's member event, so the lookup is asked for the inviter by ID rather than for a stored member).
    func awaitListedDirect(_ room: RoomId, with inviter: UserId) async throws -> DirectRoomLookup {
        try await eventually("m.direct lists the room", timeout: .seconds(60)) {
            try await read { snapshot throws(StoreFailure) in
                guard try snapshot.query(LiveIntentsOfKind.live, "sync.sharedDocumentEdit%").isEmpty else {
                    return false
                }
                return try DirectProbes.listed(room, snapshot)
            }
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
