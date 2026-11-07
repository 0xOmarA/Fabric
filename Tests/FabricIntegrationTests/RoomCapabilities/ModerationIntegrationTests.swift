import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Banning and unbanning through the production composition against tuwunel (R054, DESIGN 3.18.8): Alice signs in
/// through the production sign-in sheet and is owned by a production `ProcessRuntime`; her ban goes through the window's
/// moderation (the composer's `/ban`) and her unban through Room Settings' unbanner, both reading the room's rules from
/// her store first; the banned list reads the ban back with its reason and sender, and the server lets Bob join again.
///
/// Every step waits on an event that is sure to come (docs/TESTING.md 2, "Waiting"): the sheet's state changes, the
/// coordinator's ownership changes and commits of Alice's store, read until it holds the synced membership; no step
/// polls or keeps a deadline.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ModerationIntegrationTests {
    /// Alice, admin of a public room Bob joined, bans Bob with a reason; her store's banned list then shows him banned by her
    /// for that reason. She unbans him through the unbanner, her store reads his membership back as `leave`, the banned
    /// list is empty, and Bob's own join is accepted, so the server reads him as joined again.
    @Test func banThenUnbanThroughTheBackendLetsTheUserRejoin() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "moderation")) { @MainActor scenario in
            // Arrange
            let alice = try await scenario.instance.registerUser(prefix: "alice")
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let room = try await Self.publicRoom(by: alice, in: scenario)
            try await CapabilityRooms.join(room, as: bob, in: scenario)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let account = try CapabilityRooms.account(of: await scenario.signInOnTheSheet(user: alice.userID.rawValue, password: alice.password))
            let owner = try await scenario.acquired(account, in: runtime)
            _ = try await Self.membership(of: bob.userID, in: room, is: .join, readBy: alice.userID, in: owner)
            let moderation = RoomModeration(user: alice.userID, commands: owner.submitter, readers: owner.readers)
            let facts = RoomFacts(account: alice.userID)

            // Act
            try await moderation.moderate(bob.userID, .ban, reason: .stated("spam"), in: room)
            _ = try await Self.membership(of: bob.userID, in: room, is: .ban, readBy: alice.userID, in: owner)
            let banned = try await owner.readers.read { snapshot throws(StoreFailure) in
                try facts.bannedMembers(of: room, from: .first, size: .standard, in: snapshot)
            }.value
            let unban = await RoomUnbanner(moderation: moderation).unban(bob.userID, in: room, reason: .none)
            _ = try await Self.membership(of: bob.userID, in: room, is: .leave, readBy: alice.userID, in: owner)
            let afterUnban = try await owner.readers.read { snapshot throws(StoreFailure) in
                try facts.bannedMembers(of: room, from: .first, size: .standard, in: snapshot)
            }.value
            try await CapabilityRooms.join(room, as: bob, in: scenario)
            let onServer = try await Self.serverMembership(of: bob, in: room, scenario: scenario)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(banned.members.map(\.user) == [bob.userID])
            #expect(banned.members.map(\.reason) == [.stated("spam")])
            #expect(banned.members.map(\.bannedBy) == [alice.userID])
            #expect(unban == .queued)
            #expect(afterUnban.members.isEmpty)
            #expect(onServer == "join")
        }
    }

    /// A public room of version 11 created by `creator` (at 100), which anyone not banned may join.
    static func publicRoom(by creator: TestAccount, in scenario: GuestScenario) async throws -> RoomId {
        let body: JSONValue = ["room_version": "11", "preset": "public_chat"]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: creator)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Waits until `reader`'s store holds `membership` for `user` in `room`, reading at every commit of `owner`'s feed.
    static func membership(of user: UserId, in room: RoomId, is membership: Membership, readBy reader: UserId, in owner: AccountRuntime)
        async throws -> Bool
    {
        try await CapabilityStore.held("\(reader.rawValue)'s store to hold \(user.rawValue) as \(membership) in \(room.rawValue)", in: owner) {
            snapshot throws(StoreFailure) in
            try CapabilityStore.membership(of: user, in: room, readBy: reader, in: snapshot) == membership ? true : nil
        }
    }

    /// The membership `user`'s own member event states in `room` on the server, read by `user`.
    static func serverMembership(of user: TestAccount, in room: RoomId, scenario: GuestScenario) async throws -> String {
        let roomPath = room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.rawValue
        let userPath = user.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? user.userID.rawValue
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(roomPath)/state/m.room.member/\(userPath)"), as: user)
        return try response.document().root.decode(String.self, at: "membership")
    }
}
