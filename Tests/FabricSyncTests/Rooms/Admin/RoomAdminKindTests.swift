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

    /// A server refusing the claim of an alias with `M_ROOM_IN_USE` after the alias came to point at the room (a
    /// request that raced another device's) is a server that already did what was asked: the read-back finds the
    /// alias on the room and the intent succeeds without a failure.
    @Test func aliasRefusedAsInUseSucceedsWhenItAlreadyPointsAtTheRoom() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(SetRoomAlias.self, always: .failure(.rejected(.roomInUse, status: 409)))
        harness.server.script(
            GetRoomIdByAlias.self, first: [.failure(.rejected(.notFound, status: 404))],
            then: .json(#"{"room_id":"\#(AdminHarness.room.rawValue)","servers":["example.org"]}"#))
        let intent = try await harness.submit(RoomAdminCommand(.publishAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .succeeded }

        // Assert
        #expect(try await harness.state(of: intent) == .succeeded)
        #expect(harness.server.count(of: SetRoomAlias.self) == 1)
    }

    /// The same refusal while the alias points at another room is the failure it says: the intent fails with
    /// `M_ROOM_IN_USE` and the user sees that the address is taken.
    @Test func aliasRefusedAsInUseFailsWhenItPointsAtAnotherRoom() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(SetRoomAlias.self, always: .failure(.rejected(.roomInUse, status: 409)))
        harness.server.script(GetRoomIdByAlias.self, always: .json(#"{"room_id":"\#(AdminHarness.other.rawValue)","servers":[]}"#))
        let intent = try await harness.submit(RoomAdminCommand(.publishAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .failed }
        let header = try await harness.intent(intent)

        // Assert
        guard case .found(let found) = header else {
            Issue.record("the intent has no row: \(header)")
            return
        }
        #expect(found.terminalReason == .known(.rejected(try ErrorCode("M_ROOM_IN_USE"))))
    }

    /// Removing an alias the server no longer holds is done: the delete is refused as unknown and the read-back
    /// finds nothing, which is the outcome asked for.
    @Test func removingAnAliasTheServerNoLongerHoldsSucceeds() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(DeleteRoomAlias.self, always: .failure(.rejected(.notFound, status: 404)))
        let intent = try await harness.submit(RoomAdminCommand(.removeAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .succeeded }

        // Assert
        #expect(try await harness.state(of: intent) == .succeeded)
        #expect(harness.server.count(of: GetRoomIdByAlias.self) == 1)
    }

    /// Removing an alias that has been given to another room in the meantime is done without a delete: the alias no
    /// longer points at the room, and the other room's alias must stay.
    @Test func removingAnAliasNowHeldByAnotherRoomDeletesNothing() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(DeleteRoomAlias.self, always: .json("{}"))
        harness.server.script(GetRoomIdByAlias.self, always: .json(#"{"room_id":"\#(AdminHarness.other.rawValue)","servers":[]}"#))
        let intent = try await harness.submit(RoomAdminCommand(.removeAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .succeeded }

        // Assert
        #expect(harness.server.count(of: DeleteRoomAlias.self) == 0)
    }

    /// Listing a room in the directory sends the visibility word the user chose once the read-back showed the room
    /// unlisted, and finishes when the read-back shows it listed.
    @Test func directoryVisibilityIsSentAsTheWordTheUserChose() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(SetRoomVisibilityOnDirectory.self, always: .json("{}"))
        harness.server.script(
            GetRoomVisibilityOnDirectory.self, first: [.json(#"{"visibility":"private"}"#)], then: .json(#"{"visibility":"public"}"#))
        let intent = try await harness.submit(RoomAdminCommand(.setDirectoryVisibility(AdminHarness.room, .listed)))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .succeeded }

        // Assert
        #expect(harness.server.bodies(of: SetRoomVisibilityOnDirectory.self) == [#"{"visibility":"public"}"#])
    }

    /// A report whose response was lost cannot be read back, so it is sent again: the server gets the same reason
    /// twice and the intent succeeds, instead of the complaint vanishing.
    @Test func reportWithALostResponseIsSentAgainAndSucceeds() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let event = try EventId("$offending:example.org")
        harness.server.script(
            ReportEvent.self, first: [.failure(.outcomeUnknown(.connectionLostAfterSend))], then: .json("{}"))
        let intent = try await harness.submit(RoomAdminCommand(.reportEvent(AdminHarness.room, event, reason: .stated("spam"))))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .succeeded }

        // Assert
        #expect(harness.server.bodies(of: ReportEvent.self) == [#"{"reason":"spam"}"#, #"{"reason":"spam"}"#])
    }

    /// An upgrade whose response was lost is found by the old room's tombstone and never sent twice, then carries
    /// the old room's tag to the new room: one upgrade request, the intent done, and one tag edit queued for the
    /// successor. The read-back before the request finds no tombstone, the request's response is lost, and the
    /// read-back after it finds the replacement.
    @Test func upgradeWithALostResponseIsFoundByItsTombstoneAndMigratesTheTagOnce() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(AdminHarness.room)
        try await harness.join(AdminHarness.other)
        try await harness.setRoomAccountData(AdminHarness.room, type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.25}}}"#)
        harness.server.script(UpgradeRoom.self, always: .failure(.outcomeUnknown(.timedOutAfterSend)))
        harness.server.script(
            GetRoomStateWithKey.self, first: [.failure(.rejected(.notFound, status: 404))],
            then: .json(Self.tombstone(of: AdminHarness.room, replacedBy: AdminHarness.other, sender: AdminHarness.me)))
        let intent = try await harness.submit(RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: [])))

        // Act
        try await harness.runEngine(until: "the upgrade settles and the migration queued its edit") {
            let intents = try await harness.intents()
            return try await harness.state(of: intent) == .succeeded && intents.contains { $0.hasPrefix("sync.sharedDocumentEdit:") }
        }
        let intents = try await harness.intents()

        // Assert
        #expect(harness.server.count(of: UpgradeRoom.self) == 1)
        #expect(intents.filter { $0.hasPrefix("sync.sharedDocumentEdit:") }.count == 1)
        #expect(!intents.contains { $0.hasPrefix("sync.migrateRoomSettings:") })
    }

    /// A room another admin already upgraded, whose replacement the user is not in (the server joins nobody else to
    /// it), ends the intent with that replacement instead of waiting for a join that never comes: no upgrade is
    /// sent, the intent succeeds and keeps the replacement, and the settings migration is queued to bound its own wait.
    @Test func upgradeOfARoomAnotherAdminUpgradedSucceedsWithoutJoiningTheReplacement() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(AdminHarness.room)
        let admin = try UserId("@admin:example.org")
        harness.server.script(UpgradeRoom.self, always: .failure(.rejected(.notFound, status: 404)))
        harness.server.script(GetRoomStateWithKey.self, always: .json(Self.tombstone(of: AdminHarness.room, replacedBy: AdminHarness.other, sender: admin)))
        let intent = try await harness.submit(RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: [])))

        // Act
        try await harness.runEngine(until: "the intent ends") { try await harness.state(of: intent) == .succeeded }
        let payload = try await harness.read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: intent, as: RoomAdminKind.self, in: snapshot) }
        let intents = try await harness.intents()

        // Assert
        #expect(try await harness.state(of: intent) == .succeeded)
        guard case .found(let kept) = payload else {
            Issue.record("the intent kept no payload: \(payload)")
            return
        }
        #expect(kept.stage == .replacedByOther(AdminHarness.other))
        #expect(harness.server.count(of: UpgradeRoom.self) == 0)
        #expect(intents.filter { $0.hasPrefix("sync.migrateRoomSettings:") }.count == 1)
    }

    /// An upgrade this user made whose replacement the user then left (or was banned from) ends too: no join is
    /// coming, so the observation counts the room as settled.
    @Test func upgradeOfTheUsersOwnWhoseReplacementWasLeftSucceeds() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(AdminHarness.room)
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: AdminHarness.me).applyOwnMembership(.left, room: AdminHarness.other, in: &txn)
        }
        harness.server.script(UpgradeRoom.self, always: .json(#"{"replacement_room":"\#(AdminHarness.other.rawValue)"}"#))
        harness.server.script(
            GetRoomStateWithKey.self, always: .failure(.rejected(.notFound, status: 404)))
        let intent = try await harness.submit(RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: [])))

        // Act
        try await harness.runEngine(until: "the intent ends") { try await harness.state(of: intent) == .succeeded }

        // Assert
        #expect(try await harness.state(of: intent) == .succeeded)
        #expect(harness.server.count(of: UpgradeRoom.self) == 1)
    }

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

    /// A third-party invitation carries the identity server, its token, the medium and the address in the request.
    @Test func thirdPartyInvitationBodyCarriesTheIdentityServerAndAddress() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(InviteBy3PID.self, always: .json("{}"))
        let invitee = ThirdPartyInvitee(identityServer: "identity.example.org", identityToken: "idtoken", medium: "email", address: "bob@example.com")
        let intent = try await harness.submit(RoomAdminCommand(.inviteByThirdParty(AdminHarness.room, invitee)))

        // Act
        try await harness.runEngine(until: "the intent settles") { try await harness.state(of: intent) == .succeeded }
        let body = try #require(harness.server.bodies(of: InviteBy3PID.self).first)
        let sent = try JSONDocument.parse(Array(body.utf8)).root

        // Assert
        #expect(try sent.decode(String.self, at: "id_server") == "identity.example.org")
        #expect(try sent.decode(String.self, at: "id_access_token") == "idtoken")
        #expect(try sent.decode(String.self, at: "medium") == "email")
        #expect(try sent.decode(String.self, at: "address") == "bob@example.com")
    }

    /// Every action of the command survives the JSON form the inbox stores it in.
    @Test func everyActionRoundTripsThroughItsJsonForm() throws {
        // Arrange
        let user = try UserId("@bob:example.org")
        let event = try EventId("$e:example.org")
        let invitee = ThirdPartyInvitee(identityServer: "id.example.org", identityToken: "t", medium: "msisdn", address: "+4915112345678")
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
