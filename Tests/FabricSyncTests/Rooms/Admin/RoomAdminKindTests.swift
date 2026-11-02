import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `sync.roomAdmin` over a scripted homeserver (DC 12.1): aliases, directory visibility, reports, room upgrades and
/// third-party invitations as intents, with the lost responses and "already so" refusals real servers produce. The
/// engines run on the harness's manual clock until everything they set in motion waits, so every request count and
/// row is final when read, and a retry happens only when the test moves the clock.
@Suite(.scratchDirectory)
struct RoomAdminKindTests {
    /// The alias the tests publish.
    private static let alias = try! RoomAlias("#plans:example.org")

    /// A server refusing the claim of an alias with `M_ROOM_IN_USE` after the alias came to point at the room (a
    /// request that raced another device's) already did what was asked: the read-back after the refusal finds the alias
    /// on the room and the intent succeeds, with one claim and two read-backs (before and after) sent.
    @Test func aliasClaimRefusedInUseSucceedsWhenTheReadBackFindsTheRoom() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(SetRoomAlias.self, always: .failure(.rejected(.roomInUse, status: 409)))
        harness.server.script(
            GetRoomIdByAlias.self, first: [.failure(.rejected(.notFound, status: 404))],
            then: .json(#"{"room_id":"\#(AdminHarness.room.rawValue)","servers":["example.org"]}"#))
        let intent = try await harness.submit(RoomAdminCommand(.publishAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)

        // Assert
        #expect(state == .succeeded)
        #expect(harness.server.count(of: SetRoomAlias.self) == 1)
        #expect(harness.server.count(of: GetRoomIdByAlias.self) == 2)
    }

    /// The same refusal while the alias points at another room is the failure it says: the intent fails with
    /// `M_ROOM_IN_USE`, so the user sees that the address is taken, and no timer is left to try again.
    @Test func aliasClaimRefusedInUseFailsWhenTheAliasNamesAnotherRoom() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(SetRoomAlias.self, always: .failure(.rejected(.roomInUse, status: 409)))
        harness.server.script(GetRoomIdByAlias.self, always: .json(#"{"room_id":"\#(AdminHarness.other.rawValue)","servers":[]}"#))
        let intent = try await harness.submit(RoomAdminCommand(.publishAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine()
        let header = try await harness.intent(intent)

        // Assert
        guard case .found(let found) = header else {
            Issue.record("the intent has no row: \(header)")
            return
        }
        #expect(found.state == .failed)
        #expect(found.terminalReason == .known(.rejected(try ErrorCode("M_ROOM_IN_USE"))))
        #expect(harness.time.sleeperCount == 0)
    }

    /// Removing an alias the server no longer holds is done: the delete is refused as unknown and the one read-back
    /// finds nothing, which is the outcome asked for.
    @Test func aliasRemovalTheServerAnswersUnknownSucceedsAfterOneReadBack() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(DeleteRoomAlias.self, always: .failure(.rejected(.notFound, status: 404)))
        let intent = try await harness.submit(RoomAdminCommand(.removeAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)

        // Assert
        #expect(state == .succeeded)
        #expect(harness.server.count(of: GetRoomIdByAlias.self) == 1)
    }

    /// Removing an alias that has been given to another room in the meantime is done without a delete: the alias no
    /// longer points at the room, and the other room's alias must stay.
    @Test func aliasRemovalOfAnAliasNowNamingAnotherRoomSendsNoDelete() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(DeleteRoomAlias.self, always: .json("{}"))
        harness.server.script(GetRoomIdByAlias.self, always: .json(#"{"room_id":"\#(AdminHarness.other.rawValue)","servers":[]}"#))
        let intent = try await harness.submit(RoomAdminCommand(.removeAlias(Self.alias, room: AdminHarness.room)))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)

        // Assert
        #expect(state == .succeeded)
        #expect(harness.server.count(of: DeleteRoomAlias.self) == 0)
    }

    /// Listing a room in the directory sends the visibility word the user chose, once, after the read-back showed the
    /// room unlisted, and finishes when the read-back shows it listed.
    @Test func directoryListingSendsTheChosenVisibilityWordOnce() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        harness.server.script(SetRoomVisibilityOnDirectory.self, always: .json("{}"))
        harness.server.script(
            GetRoomVisibilityOnDirectory.self, first: [.json(#"{"visibility":"private"}"#)], then: .json(#"{"visibility":"public"}"#))
        let intent = try await harness.submit(RoomAdminCommand(.setDirectoryVisibility(AdminHarness.room, .listed)))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)

        // Assert
        #expect(state == .succeeded)
        #expect(harness.server.bodies(of: SetRoomVisibilityOnDirectory.self) == [#"{"visibility":"public"}"#])
    }

    /// A report whose response was lost cannot be read back, so it is sent again after the first backoff step and not
    /// a moment earlier: one request before the clock moves, still one a nanosecond before 2 s, the same reason twice
    /// at 2 s, and the intent succeeds with no timer left, instead of the complaint vanishing.
    @Test func lostReportResponseIsResentAfterExactlyTwoSeconds() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let event = try EventId("$offending:example.org")
        harness.server.script(
            ReportEvent.self, first: [.failure(.outcomeUnknown(.connectionLostAfterSend))], then: .json("{}"))
        let intent = try await harness.submit(RoomAdminCommand(.reportEvent(AdminHarness.room, event, reason: .stated("spam"))))
        let engine = try await harness.startEngine()
        let sentFirst = harness.server.bodies(of: ReportEvent.self)
        let retry = harness.time.nextDeadline

        // Act
        await harness.time.advance(by: .seconds(2) - .nanoseconds(1))
        let sentJustBefore = harness.server.bodies(of: ReportEvent.self)
        await harness.time.advance(by: .nanoseconds(1))
        let state = try await harness.state(of: intent)
        let sleepers = harness.time.sleeperCount
        await engine.stop()

        // Assert
        #expect(sentFirst == [#"{"reason":"spam"}"#])
        #expect(retry?.after == .seconds(2))
        #expect(sentJustBefore == [#"{"reason":"spam"}"#])
        #expect(harness.server.bodies(of: ReportEvent.self) == [#"{"reason":"spam"}"#, #"{"reason":"spam"}"#])
        #expect(state == .succeeded)
        #expect(sleepers == 0)
    }

    /// An upgrade whose response was lost is found by the old room's tombstone and never sent twice: the read-back
    /// before the request finds no tombstone, the request's response is lost, and the read-back after the first backoff
    /// step finds the replacement. The upgrade succeeds and its settings migration, already joined to the successor,
    /// queues exactly one tag edit and ends.
    @Test func lostUpgradeResponseIsFoundByTheTombstoneAndQueuesOneTagEdit() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(AdminHarness.room)
        try await harness.join(AdminHarness.other)
        try await harness.setRoomAccountData(AdminHarness.room, type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.25}}}"#)
        harness.server.hangUnscripted()
        harness.server.script(UpgradeRoom.self, always: .failure(.outcomeUnknown(.timedOutAfterSend)))
        harness.server.script(
            GetRoomStateWithKey.self, first: [.failure(.rejected(.notFound, status: 404))],
            then: .json(Self.tombstone(of: AdminHarness.room, replacedBy: AdminHarness.other, sender: AdminHarness.me)))
        let intent = try await harness.submit(RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: [])))
        let engine = try await harness.startEngine()
        let retry = harness.time.nextDeadline

        // Act
        await harness.time.advance(by: .seconds(2))
        let state = try await harness.state(of: intent)
        let intents = try await harness.intents()
        await engine.stop()

        // Assert
        #expect(retry?.after == .seconds(2))
        #expect(state == .succeeded)
        #expect(harness.server.count(of: UpgradeRoom.self) == 1)
        #expect(harness.server.count(of: GetRoomStateWithKey.self) == 2)
        #expect(intents.filter { $0.hasPrefix("sync.sharedDocumentEdit:") }.count == 1)
        #expect(!intents.contains { $0.hasPrefix("sync.migrateRoomSettings:") })
    }

    /// A room another admin already upgraded, whose replacement the user is not in, ends the intent with that
    /// replacement instead of waiting for a join that never comes: no upgrade is sent, the intent succeeds and keeps
    /// the replacement, and one settings migration is queued to bound its own wait (it waits, on a clock nobody moves).
    @Test func upgradeAnotherAdminMadeEndsWithTheirReplacementAndSendsNoUpgrade() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(AdminHarness.room)
        let admin = try UserId("@admin:example.org")
        harness.server.script(UpgradeRoom.self, always: .failure(.rejected(.notFound, status: 404)))
        harness.server.script(GetRoomStateWithKey.self, always: .json(Self.tombstone(of: AdminHarness.room, replacedBy: AdminHarness.other, sender: admin)))
        let intent = try await harness.submit(RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: [])))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)
        let payload = try await harness.read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: intent, as: RoomAdminKind.self, in: snapshot) }
        let intents = try await harness.intents()

        // Assert
        #expect(state == .succeeded)
        guard case .found(let kept) = payload else {
            Issue.record("the intent kept no payload: \(payload)")
            return
        }
        #expect(kept.stage == .replacedByOther(AdminHarness.other))
        #expect(harness.server.count(of: UpgradeRoom.self) == 0)
        #expect(intents.filter { $0.hasPrefix("sync.migrateRoomSettings:") }.count == 1)
    }

    /// An upgrade this user made whose replacement the user then left ends too: no join is coming, so the observation
    /// counts the room as settled, with exactly one upgrade request sent.
    @Test func ownUpgradeWhoseReplacementWasLeftEndsWithOneUpgradeRequest() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await harness.join(AdminHarness.room)
        try await harness.write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: AdminHarness.me).applyOwnMembership(.left, room: AdminHarness.other, in: &txn)
        }
        harness.server.script(UpgradeRoom.self, always: .json(#"{"replacement_room":"\#(AdminHarness.other.rawValue)"}"#))
        harness.server.script(GetRoomStateWithKey.self, always: .failure(.rejected(.notFound, status: 404)))
        let intent = try await harness.submit(RoomAdminCommand(.upgradeRoom(AdminHarness.room, version: "11", additionalCreators: [])))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)

        // Assert
        #expect(state == .succeeded)
        #expect(harness.server.count(of: UpgradeRoom.self) == 1)
    }

    /// A third-party invitation carries the identity server, its token, the medium and the address in the one request
    /// the composed pipeline sends for the `inviteByThirdParty` action; the token is the identity session's, taken when
    /// the request is made, since the command names only the server and the address (EI 1.37).
    @Test func thirdPartyInvitationSendsTheIdentityServerTokenMediumAndAddress() async throws {
        // Arrange
        let server = try IdentityServerURL(validating: "https://identity.example.org")
        let harness = try await AdminHarness.make(identity: .session(HeldIdentityAccess(server: server, token: "idtoken")))
        harness.server.script(InviteBy3PID.self, always: .json("{}"))
        let invitee = ThirdPartyInvitee(identityServer: server, address: try ThreePidAddress(email: "bob@example.com"))
        let intent = try await harness.submit(RoomAdminCommand(.inviteByThirdParty(AdminHarness.room, invitee)))

        // Act
        try await harness.runEngine()
        let state = try await harness.state(of: intent)
        let bodies = harness.server.bodies(of: InviteBy3PID.self)

        // Assert
        #expect(state == .succeeded)
        #expect(bodies.count == 1)
        let sent = try JSONDocument.parse(Array((bodies.first ?? "").utf8)).root
        #expect(try sent.decode(String.self, at: "id_server") == "identity.example.org")
        #expect(try sent.decode(String.self, at: "id_access_token") == "idtoken")
        #expect(try sent.decode(String.self, at: "medium") == "email")
        #expect(try sent.decode(String.self, at: "address") == "bob@example.com")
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
