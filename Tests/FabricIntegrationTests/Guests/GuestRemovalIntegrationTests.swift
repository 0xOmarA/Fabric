import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Rooms a member sets up for a guest on a tuwunel instance, for the guest integration tests that still run there. (The
/// removal test this file held runs in process: `GuestRemovalTests` of FabricRuntimeTests.)
enum GuestRooms {
    /// One room the guest joins.
    static func joinOne(_ run: GuestRun, member: TestAccount) async throws -> RoomId {
        let room = try await createRoom(as: member, in: run.scenario)
        try await join(room, run: run)
        try await waitForRooms([room], of: run)
        return room
    }

    /// A public room with `m.room.guest_access` `can_join`.
    static func createRoom(as member: TestAccount, in scenario: GuestScenario) async throws -> RoomId {
        let body: JSONValue = [
            "preset": "public_chat",
            "initial_state": [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]],
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: member)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Submits the guest's join through the production submitter of its owner.
    static func join(_ room: RoomId, run: GuestRun) async throws {
        let owner = try await run.scenario.owner(of: run.account, in: run.runtime)
        _ = try await owner.submitter.submit(
            try Command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), origin: .ui))
    }

    /// Waits until the guest's store holds `rooms` as joined or invited.
    static func waitForRooms(_ rooms: [RoomId], of run: GuestRun) async throws {
        let reads = GuestStoreReads(paths: run.scenario.paths, profile: .host)
        let account = run.account
        _ = try await eventuallyFinds("the guest's store holds its rooms", timeout: .seconds(60)) {
            let held = try await reads.joinedOrInvitedRooms(of: account)
            return Set(rooms).isSubset(of: Set(held)) ? held : nil
        }
    }

    /// The membership `user`'s member event states in `room`, read by `member`.
    static func membership(of user: UserId, in room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws -> String {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(encoded(room.rawValue))/state/m.room.member/\(encoded(user.rawValue))"),
            as: member)
        return (try? response.document().root.decode(String.self, at: "membership")) ?? "status \(response.status)"
    }

    /// A path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}
