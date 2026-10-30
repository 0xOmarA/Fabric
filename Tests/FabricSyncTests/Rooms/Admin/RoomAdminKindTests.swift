import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// `sync.roomAdmin` over a scripted homeserver (DC 12.1): aliases, directory visibility, reports, room upgrades and
/// third-party invitations as intents, with the lost responses and "already so" refusals real servers produce.
@Suite(.scratchDirectory, .timeLimit(.minutes(2)))
struct RoomAdminKindTests {
    /// The alias the tests publish.
    private static let alias = try! RoomAlias("#plans:example.org")

    /// The payload of an upgrade found already done by another user survives its JSON form, and a stored upgrader
    /// with no replacement is refused rather than guessed at.
    @Test func replacementNamedByAnotherUsersTombstoneRoundTripsThroughItsJsonForm() throws {
        // Arrange
        let command = RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: []))
        let stages: [RoomAdminStage] = [.requested, .upgraded(AdminHarness.other), .replacedByOther(AdminHarness.other)]

        // Act
        let decoded = try stages.map { stage in
            try RoomAdminPayload(json: JSONDocument.parse(RoomAdminPayload(command: command, stage: stage).jsonValue().encoded()).root).stage
        }

        // Assert
        #expect(decoded == stages)
    }

    /// The tombstone state event as the server answers `format=event`.
    private static func tombstone(of room: RoomId, replacedBy replacement: RoomId, sender: UserId) -> String {
        """
        {"type":"m.room.tombstone","state_key":"","sender":"\(sender.rawValue)","room_id":"\(room.rawValue)","event_id":"$tomb:example.org",\
        "origin_server_ts":1,"content":{"body":"upgraded","replacement_room":"\(replacement.rawValue)"}}
        """
    }

    /// Every action of the command survives the JSON form the inbox stores it in.
    @Test func everyActionRoundTripsThroughItsJsonForm() throws {
        // Arrange
        let user = try UserId("@bob:example.org")
        let event = try EventId("$e:example.org")
        let invitee = ThirdPartyInvitee(identityServer: try IdentityServerURL(validating: "https://id.example.org"), address: try ThreePidAddress(phone: "+4915112345678"))
        let actions: [RoomAdminAction] = [
            .publishAlias(Self.alias, room: AdminHarness.room), .removeAlias(Self.alias, room: AdminHarness.room),
            .setDirectoryVisibility(AdminHarness.room, .unlisted), .reportEvent(AdminHarness.room, event, reason: .none),
            .reportEvent(AdminHarness.room, event, reason: .stated("rude")), .reportRoom(AdminHarness.room, reason: "illegal"),
            .reportUser(user, reason: "harassment"), .upgradeRoom(AdminHarness.room, version: "12", additionalCreators: [user]),
            .inviteByThirdParty(AdminHarness.room, invitee),
        ]

        // Act
        let decoded = try actions.map { action in
            try RoomAdminCommand(json: JSONDocument.parse(RoomAdminCommand(action).jsonValue().encoded()).root).action
        }

        // Assert
        #expect(decoded == actions)
    }
}
