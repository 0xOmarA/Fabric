import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The rooms a guest keeps through its upgrade in place (EI 1.36 steps 5 and 6, DC 9.10), beside the invited room
/// `GuestUpgradeInPlaceRuntimeTests` follows: a public room the guest joined without an invite and a direct chat it
/// accepted while it was a guest, whose `m.direct` entry a guest may not write and holds on the Mac (`direct_held`).
/// Through the production `ProcessRuntime` against a `ServerModel` that upgrades guests in place keeping the old token
/// (`GuestUpgradeWorld`); every wait is for the runtime to settle, and no clock moves.
@Suite(.serialized, .scratchDirectory)
struct GuestUpgradeKeepsRoomsTests {
    /// Carol creates a public room that lets guests join and a direct chat inviting the guest (`is_direct`); the guest
    /// joins both through its runtime. After the upgrade the model shows the user joined to both with the guest's
    /// membership events unchanged (a join in the public room, the invite and the join in the chat), the runtime sent no
    /// membership request after the upgrade began, no `m.direct` was written while it was a guest, and the account's
    /// `m.direct` on the server lists the chat under Carol.
    @Test func anInPlaceUpgradeKeepsARoomJoinedWithoutAnInviteAndPublishesTheHeldDirectChat() async throws {
        // Arrange
        let world = try await GuestUpgradeWorld.start()
        let carol = try world.model.registerUser("carol")
        let open = try await KeptRooms.create(by: carol, body: ["preset": "public_chat", "initial_state": [KeptRooms.canJoin]], on: world)
        let direct = try await KeptRooms.create(
            by: carol, body: ["preset": "private_chat", "is_direct": true, "invite": [.string(world.guest.userId.rawValue)]], on: world)
        await world.time.settle()
        try await KeptRooms.join(open, in: world)
        try await KeptRooms.join(direct, in: world)
        let before = world.server.exchanges.count
        let openBefore = world.guestMemberships(in: open)
        let directBefore = world.guestMemberships(in: direct)
        let directWritesBefore = KeptRooms.directWrites(in: world, positions: 0..<before)

        // Act
        let outcome = await world.upgrade()
        let membershipRequests = world.membershipRequests(since: before)
        let openAfter = world.guestMemberships(in: open)
        let directAfter = world.guestMemberships(in: direct)
        let listed = await KeptRooms.directRooms(under: carol.userId, in: world)
        await world.quit()

        // Assert
        #expect(outcome == .upgraded)
        #expect(openBefore.map(\.membership) == ["join"])
        #expect(directBefore.map(\.membership) == ["invite", "join"])
        #expect(openAfter == openBefore)
        #expect(directAfter == directBefore)
        #expect(world.model.membership(of: world.guest.userId, in: open) == "join")
        #expect(world.model.membership(of: world.guest.userId, in: direct) == "join")
        #expect(membershipRequests == [])
        #expect(directWritesBefore == 0)
        #expect(listed == [direct.rawValue])
    }
}

/// The rooms of the test and its reads of the model.
enum KeptRooms {
    /// The initial state that lets guests join.
    static let canJoin: JSONValue = ["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]

    /// A room `creator` creates with `body`.
    static func create(by creator: ModelAccount, body: JSONValue, on world: GuestUpgradeWorld) async throws -> RoomId {
        let reply = await world.server.exchange(
            ServerRequest(.post, "/_matrix/client/v3/createRoom", body: .bytes(body.encoded()), caller: .bearer(creator.accessToken)))
        guard case .answered(let answer) = reply, answer.status == 200, let room = try? JSONDocument.parse(answer.body).root.decode(String.self, at: "room_id")
        else {
            throw GuestUpgradeWorldError.notOwned
        }
        return try RoomId(room)
    }

    /// The guest's runtime joins `room` as the window's Join does.
    static func join(_ room: RoomId, in world: GuestUpgradeWorld) async throws {
        let owner = try await world.owner()
        _ = try await owner.submitter.submit(try Command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), origin: .ui))
        _ = try await owner.owner.importer.importPending()
        await world.time.settle()
    }

    /// The writes of `m.direct` among the server's exchanges at `positions`.
    static func directWrites(in world: GuestUpgradeWorld, positions: Range<Int>) -> Int {
        let exchanges = world.server.exchanges
        return exchanges[positions.clamped(to: exchanges.indices)].filter { $0.request.method == .put && $0.request.path.hasSuffix("/account_data/m.direct") }
            .count
    }

    /// The rooms the account's `m.direct` on the server lists under `user`.
    static func directRooms(under user: UserId, in world: GuestUpgradeWorld) async -> [String] {
        let own = world.guest.userId.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? world.guest.userId.rawValue
        let reply = await world.server.exchange(ServerRequest(.get, "/_matrix/client/v3/user/\(own)/account_data/m.direct", caller: .account(world.key)))
        guard case .answered(let answer) = reply, answer.status == 200,
            let listed = try? JSONDocument.parse(answer.body).root.decode([String].self, at: JSONKey(user.rawValue))
        else {
            return []
        }
        return listed
    }
}
