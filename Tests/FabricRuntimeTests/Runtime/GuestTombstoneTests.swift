import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A guest follows a tombstone (DC 9.8, 9.10, ES 1.4.7): it joins the successor by room ID, and the chat stays direct
/// through the held row the migration copies, with no shared-document write; once it is a member, its `m.direct` lists
/// both rooms. The guest is owned by a production `ProcessRuntime` over the `ServerModel` (`GuestWorld`), every read
/// follows an idle settle, and every request of the guest's device is held against the spec's own guest list for v1.19.
/// Bob upgrades the room as tuwunel does it (EI T6): a successor whose `m.room.create` names the predecessor, a tombstone
/// in the old room, and an `/invite` to the successor whose member event carries no `is_direct` (tuwunel's room upgrade is
/// the subject of no test here; what the client sees of it is).
@Suite(.serialized, .scratchDirectory)
struct GuestTombstoneTests {
    /// Bob starts a direct chat with the guest (`is_direct`), which the guest accepts through its production join, so its
    /// store holds the chat direct under Bob (`direct_held`). Bob then replaces the room and invites the guest to the
    /// successor without `is_direct`, so only the migration can mark the successor direct. The guest's "Join the new
    /// room" (the two production commands of `SuccessorJoinCommands`) joins the successor through
    /// `POST /rooms/{roomId}/join` with no `server_name` or `via`, writes no shared document (account data, tags, push
    /// rules), and the successor is held direct under Bob as the predecessor is. After an in-place upgrade the account's
    /// `m.direct` on the server lists both rooms under Bob.
    @Test func aGuestFollowsATombstoneByRoomIdAndKeepsTheChatDirectThroughItsUpgrade() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept))
        let launch = try await world.launch()
        let bob = try world.model.registerUser("bob")
        let old = try await GuestTombstoneSteps.createRoom(
            as: bob, in: world, ["preset": "private_chat", "is_direct": true, "invite": [.string(world.guest.userId.rawValue)]])
        try await launch.join(old)
        let heldOldBefore = try await GuestTombstoneSteps.heldInviter(of: old, in: launch)
        let new = try await GuestTombstoneSteps.createRoom(
            as: bob, in: world, ["preset": "private_chat", "creation_content": ["predecessor": ["room_id": .string(old.rawValue)]]])
        await world.act(
            as: bob, .put, "/_matrix/client/v3/rooms/\(GuestWorld.segment(old))/state/m.room.tombstone/",
            body: ["body": "This room has been replaced", "replacement_room": .string(new.rawValue)])
        await world.act(
            as: bob, .post, "/_matrix/client/v3/rooms/\(GuestWorld.segment(new))/invite", body: ["user_id": .string(world.guest.userId.rawValue)])
        let invitedDirect = world.model.timeline(of: new).last { $0.type == "m.room.member" && $0.stateKey == world.guest.userId.rawValue }?
            .content.field("is_direct")
        let commands = SuccessorJoinCommands(predecessor: old, successor: new, tombstoneSender: bob.userId)
        let start = world.server.exchanges.count

        // Act
        try await launch.submit(commands.join, lane: .serial(.room(new)))
        try await launch.submit(commands.migration, lane: .independent)
        let held = try await GuestTombstoneSteps.heldInviter(of: new, in: launch)
        let heldOld = try await GuestTombstoneSteps.heldInviter(of: old, in: launch)
        let requests = world.guestRequests(from: start)
        let outcome = await launch.upgrade(answering: .registrationToken("model-registration-token"))
        let direct = await GuestTombstoneSteps.directRooms(under: bob.userId, in: world)
        await launch.quit()
        world.server.shutDown()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))
        let joins = requests.filter { $0.method == .post && $0.path.contains("/join") }

        // Assert
        #expect(heldOldBefore == bob.userId.rawValue)
        #expect(invitedDirect == nil)
        #expect(held == bob.userId.rawValue)
        #expect(heldOld == bob.userId.rawValue)
        #expect(joins.map(\.path) == ["/_matrix/client/v3/rooms/\(GuestWorld.segment(new))/join"])
        #expect(joins.allSatisfy { $0.queryValue("server_name") == nil && $0.queryValue("via") == nil })
        #expect(requests.filter(GuestTombstoneSteps.isSharedDocumentWrite).map(\.path) == [])
        #expect(unlisted == [])
        #expect(outcome == .upgraded)
        #expect(Set(direct) == Set([old.rawValue, new.rawValue]))
    }
}

/// The steps of the tombstone test.
enum GuestTombstoneSteps {
    /// Creates a room as `account` with `body` and returns its ID once the guest's runtime settled.
    static func createRoom(as account: ModelAccount, in world: GuestWorld, _ body: JSONValue) async throws -> RoomId {
        let reply = await world.act(as: account, .post, "/_matrix/client/v3/createRoom", body: body)
        guard case .answered(let answer) = reply, answer.status == 200,
            let room = try? JSONDocument.parse(answer.body).root.decode(String.self, at: "room_id")
        else {
            throw GuestTombstoneError.roomNotCreated("\(reply)")
        }
        return try RoomId(room)
    }

    /// The inviter under whom the guest's store holds `room` direct (`direct_held`), nil when it holds it not.
    static func heldInviter(of room: RoomId, in launch: GuestLaunch) async throws -> String? {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(GuestHeldDirectQuery.inviter, room.rawValue).first
        }.value
    }

    /// The rooms the guest's `m.direct` on the server lists under `user`.
    static func directRooms(under user: UserId, in world: GuestWorld) async -> [String] {
        let user = user.rawValue
        let guest = world.guest.userId.rawValue
        let path = "/_matrix/client/v3/user/\(guest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? guest)/account_data/m.direct"
        let reply = await world.act(as: world.guest, .get, path)
        guard case .answered(let answer) = reply, answer.status == 200,
            let listed = try? JSONDocument.parse(answer.body).root.decode([String].self, at: JSONKey(user))
        else {
            return []
        }
        return listed
    }

    /// Whether `request` writes a shared document: account data, a room tag or a push rule.
    static func isSharedDocumentWrite(_ request: ServerRequest) -> Bool {
        request.method != .get && (request.path.contains("/account_data/") || request.path.contains("/tags/") || request.path.contains("/pushrules/"))
    }
}

/// Why the tombstone test could not go on.
enum GuestTombstoneError: Error {
    /// The model did not create the room; its answer.
    case roomNotCreated(String)
}

/// A held direct chat's inviter.
private enum GuestHeldDirectQuery: StoreQuery {
    /// By room ID.
    case inviter

    /// The room ID.
    typealias Bindings = String
    /// The inviter's user ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.user_id FROM direct_held AS d JOIN room_ref AS r ON r.room_nid = d.room_nid
        JOIN user_ref AS u ON u.user_nid = d.inviter_nid WHERE r.room_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
