import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Room Settings' Permissions and server ACL edits through the app's production composition against tuwunel (W12.2,
/// W14.10; the A26 repair R053 and the A33 repair R059; DC 13.3; `_index.md` power levels, `rooms/v12.md` auth rules
/// 10.1 to 10.10, `server_acls.md`): each edit lands in the server's `m.room.power_levels` or `m.room.server_acl` with
/// every other entry as it was, a version 12 creator is never named, and an ACL edit keeps `allow` and
/// `allow_ip_literals`, each read back from the server's own state as the account's user.
///
/// Every backend is the one `AccountSurface` hands the window (`admin.roomSettings`). Nothing waits on a clock: each edit
/// is followed by Room Settings' own follower until the server took or refused it, and an edit that queued nothing ends
/// the wait at once.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct PowerLevelAndServerACLCapabilityTests {
    /// `levels` with `key` set to `value`, every member in key order, so it compares with the server's read-back
    /// whatever order the server wrote the members in.
    static func expected(_ levels: JSONObject?, setting key: JSONKey, to value: JSONValue) -> JSONObject {
        var object = levels ?? JSONObject()
        object[key] = value
        return RoomAdminSteps.sortedMembers(object)
    }

    /// `member` joins `room` on the server at `inviter`'s invitation, not through the app.
    static func join(_ member: TestAccount, to room: RoomId, invitedBy inviter: TestAccount, in scenario: AppSurfaceScenario) async throws {
        let invite = "/_matrix/client/v3/rooms/\(PublishedRooms.encoded(room.rawValue))/invite"
        _ = try await scenario.instance.request(RawAdminRequest(method: .post, path: invite, body: ["user_id": .string(member.userID.rawValue)]), as: inviter)
            .requiring(status: 200..<300, path: "invite")
        try await UpgradeSteps.join(room, as: member, in: scenario)
    }

    /// R053: promoting Carol, a member, to moderator lands `users[carol]` 50 in the server's power levels; every other
    /// entry (the creator's 100 in `users`, every action level) is as the server had it. The room is version 11, whose
    /// creator is listed in `users`: a version 12 room (tuwunel's default) lists no creator, so an edit that dropped the
    /// other users would read back the same.
    @Test func promoteMemberToModeratorLandsInPowerLevels() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-power-promote"), user: "alice") { scenario in
            // Arrange
            let carol = try await scenario.instance.registerUser(prefix: "carol")
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans", "room_version": "11"], in: scenario)
            try await Self.join(carol, to: room, invitedBy: scenario.user, in: scenario)
            let before = try await RoomAdminSteps.serverState("m.room.power_levels", of: room, readBy: scenario.user, in: scenario)
            var users = RoomAdminSteps.object("users", of: before)
            users[JSONKey(carol.userID.rawValue)] = 50

            // Act
            let outcome = await scenario.surface.admin.roomSettings.setLevel(.user(carol.userID), to: try PowerLevel(50), in: room)
            let end = await RoomAdminSteps.end(of: outcome, in: scenario)
            let after = try await RoomAdminSteps.serverState("m.room.power_levels", of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect(end == .accepted)
            #expect(after.map(RoomAdminSteps.sortedMembers) == Self.expected(before, setting: "users", to: .object(users)))
        }
    }

    /// R053: setting the ban level to Admin lands `ban` 100 in the server's power levels and leaves every other entry as
    /// the server had it.
    @Test func setBanLevelToAdminLandsInPowerLevels() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-power-ban"), user: "alice") { scenario in
            // Arrange
            let room = try await RoomAdminSteps.roomHeld(["preset": "private_chat", "name": "Plans"], in: scenario)
            let before = try await RoomAdminSteps.serverState("m.room.power_levels", of: room, readBy: scenario.user, in: scenario)

            // Act
            let outcome = await scenario.surface.admin.roomSettings.setLevel(.action(.scalar(.ban)), to: try PowerLevel(100), in: room)
            let end = await RoomAdminSteps.end(of: outcome, in: scenario)
            let after = try await RoomAdminSteps.serverState("m.room.power_levels", of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect(end == .accepted)
            #expect(after.map(RoomAdminSteps.sortedMembers) == Self.expected(before, setting: "ban", to: 100))
        }
    }

    /// R053, `rooms/v12.md` rule 10.4: in a version 12 room Alice created with Bob as a co-creator, a level for Bob is
    /// refused before anything is queued (tuwunel would reject power levels naming a creator), and promoting Carol, a
    /// member, lands `users[carol]` 50 while `users` names neither creator.
    @Test func version12RoomPromotionNeverNamesTheCreator() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-power-v12"), user: "alice") { scenario in
            // Arrange
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let carol = try await scenario.instance.registerUser(prefix: "carol")
            let room = try await RoomAdminSteps.roomHeld(
                [
                    "preset": "private_chat", "name": "Plans", "room_version": "12",
                    "creation_content": ["additional_creators": [.string(bob.userID.rawValue)]],
                ], in: scenario)
            try await Self.join(carol, to: room, invitedBy: scenario.user, in: scenario)
            let settings = scenario.surface.admin.roomSettings

            // Act
            let creator = await settings.setLevel(.user(bob.userID), to: try PowerLevel(50), in: room)
            let promotion = await settings.setLevel(.user(carol.userID), to: try PowerLevel(50), in: room)
            let end = await RoomAdminSteps.end(of: promotion, in: scenario)
            let levels = try await RoomAdminSteps.serverState("m.room.power_levels", of: room, readBy: scenario.user, in: scenario)
            let users = RoomAdminSteps.object("users", of: levels)

            // Assert
            #expect(creator == .refused(.permissions(.creatorNotListed(bob.userID))))
            #expect(end == .accepted)
            #expect(users[JSONKey(carol.userID.rawValue)] == 50)
            #expect(users[JSONKey(scenario.user.userID.rawValue)] == nil)
            #expect(users[JSONKey(bob.userID.rawValue)] == nil)
        }
    }

    /// R059: blocking evil.example lands it in the server's ACL `deny` with `allow` and `allow_ip_literals` as they were;
    /// unblocking it leaves `deny` without it.
    @Test func blockServerThenUnblockReadsBack() async throws {
        try await AppSurfaceScenario.with(InstanceVariant(suite: "ag-acl-block"), user: "alice") { scenario in
            // Arrange
            let acl: JSONValue = ["allow": ["*"], "deny": [], "allow_ip_literals": false]
            let room = try await RoomAdminSteps.roomHeld(
                ["preset": "private_chat", "name": "Plans", "initial_state": [["type": "m.room.server_acl", "state_key": "", "content": acl]]], in: scenario)
            let evil = try ACLPattern("evil.example")
            let settings = scenario.surface.admin.roomSettings

            // Act
            let blocked = await RoomAdminSteps.end(of: await settings.editServerACL(.add(.deny, evil), in: room), in: scenario)
            let whileBlocked = try await RoomAdminSteps.serverState("m.room.server_acl", of: room, readBy: scenario.user, in: scenario)
            let unblocked = await RoomAdminSteps.end(of: await settings.editServerACL(.remove(.deny, evil), in: room), in: scenario)
            let afterUnblocking = try await RoomAdminSteps.serverState("m.room.server_acl", of: room, readBy: scenario.user, in: scenario)

            // Assert
            #expect(blocked == .accepted)
            #expect(whileBlocked?["deny"] == ["evil.example"])
            #expect(whileBlocked?["allow"] == ["*"])
            #expect(whileBlocked?["allow_ip_literals"] == false)
            #expect(unblocked == .accepted)
            #expect(afterUnblocking?["deny"] == [])
            #expect(afterUnblocking?["allow"] == ["*"])
        }
    }
}
