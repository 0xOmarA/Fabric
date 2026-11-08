import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The settings surfaces' readers over what tuwunel syncs (`image_packs.md`, `recent_emoji.md`,
/// `invite_permission.md`, `guest_access.md`, `server_acls.md`): the state events and account-data documents are
/// written through the server (by Fabric's own edits and commands where Fabric writes them), synced into the
/// account store, and read back through the readers the settings forms use.
@Suite(.scratchDirectory)
struct SettingsIntegrationTests {
    /// A pack's content with one image per shortcode.
    private static func pack(_ name: String, _ shortcodes: [String]) -> JSONValue {
        let images = JSONObject(
            members: shortcodes.map { JSONObject.Member(key: JSONKey($0), value: ["url": .string("mxc://fabric.test/\($0)"), "body": .string("\($0) body")]) })
        return ["pack": ["display_name": .string(name)], "images": .object(images)]
    }

    /// Image packs, recent emoji, the invite setting, guest access and a server ACL written through tuwunel read
    /// back through Fabric's readers after sync: the pack a user enabled globally comes before the room's own pack,
    /// recent emoji are ordered by recency and by count, a blocked-invites setting reads as blocking, a room opened
    /// to guests reads as `can_join`, and the ACL reads as its lists with the literal flag. The guest-access command and
    /// every edit succeed first; the store is then read at its commits until every setting has arrived, and the values
    /// and orders are the test's to check.
    @Test
    func settingsRoundTripThroughTuwunelSyncAndReaders() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let home = try await fixture.createRoom(name: "Home")
            let party = try await fixture.createRoom(name: "Party Pack Room")
            try await fixture.sendState("m.room.image_pack", key: "cats", content: Self.pack("Cats", ["cat_wave", "cat_sit"]), to: home)
            try await fixture.sendState("m.room.image_pack", key: "party", content: Self.pack("Party", ["confetti"]), to: party)
            try await fixture.sendState(
                "m.room.server_acl", content: ["allow": ["*"], "deny": ["bad.example.org"], "allow_ip_literals": false], to: home)
            let enable = try KeyedDocumentEdit(.imagePackRooms(.enable(party, StateKey("party"))))
            let used = try [KeyedDocumentEdit(.recentEmoji(.used(try RecentEmoji("🎉")))), KeyedDocumentEdit(.recentEmoji(.used(try RecentEmoji("🎉")))), KeyedDocumentEdit(.recentEmoji(.used(try RecentEmoji("👍"))))]
            let block = try KeyedDocumentEdit(.invitePermission(.setDefaultAction(.block)))

            // Act
            let outcome = try await owner.running { _ in
                _ = try await owner.untilCommitted("the store holds both rooms") { snapshot throws(StoreFailure) -> Bool? in
                    let homeJoined = try EngineProbes.ownMembership(of: home, snapshot) == 1
                    let partyJoined = try EngineProbes.ownMembership(of: party, snapshot) == 1
                    return homeJoined && partyJoined ? true : nil
                }
                let creator = IntentCreator(kinds: owner.kinds)
                try await owner.write { txn throws(StoreFailure) in
                    for room in [home, party] {
                        _ = try RefreshRoomStateKind.enqueue(room, creator: creator, trace: TraceID.random(), in: &txn)
                    }
                }
                var settlements = [try await owner.settledOnCommits(try await owner.submit(try RoomGuestAccess.canJoin.command(in: home), lane: .serial(.room(home))))]
                var edits: [IntentID] = []
                for edit in [enable, block] + used {
                    edits.append(try await owner.submit(EditSharedDocumentCommand(edit), lane: edit.lane))
                }
                for edit in edits {
                    settlements.append(try await owner.settledOnCommits(edit))
                }
                let settings = try await owner.untilCommitted("every setting has arrived in the synced store") { snapshot throws(StoreFailure) -> SettingsOutcome? in
                    let settings = try Self.read(home, in: snapshot)
                    let guestsKnown = if case .known = settings.guests { true } else { false }
                    let invitesStored = try !snapshot.query(GlobalDocumentProbe.ofType, "m.invite_permission_config").isEmpty
                    let arrived = settings.packs.packs.count == 2 && guestsKnown && invitesStored && settings.emoji.recent.count == 2
                    return arrived ? settings : nil
                }
                return SettingsRoundTrip(settlements: settlements, settings: settings)
            }
            await owner.release()

            // Assert
            #expect(outcome.settlements == Array(repeating: .gone, count: 6))
            #expect(outcome.settings.packs.packs.map { [$0.id.room.rawValue, $0.id.stateKey] } == [[party.rawValue, "party"], [home.rawValue, "cats"]])
            #expect(outcome.settings.packs.packs.map(\.source) == [.enabledGlobally, .thisRoom])
            #expect(outcome.settings.packs.incompleteRooms.isEmpty)
            #expect(outcome.settings.guests == .known(.canJoin))
            #expect(outcome.settings.acl == .known(ServerACLDisplay(allow: ["*"], deny: ["bad.example.org"], allowsIPLiterals: false)))
            #expect(outcome.settings.invites == .blockAll)
            #expect(outcome.settings.emoji.recent == ["👍", "🎉"])
            #expect(outcome.settings.emoji.frequent == ["🎉", "👍"])
        }
    }

    /// Blocking invitations through Fabric's edit of `m.invite_permission_config` makes tuwunel refuse another user's
    /// invitation with `M_INVITE_BLOCKED`, and lifting it lets the same invitation through. The other way round, an
    /// invitation Fabric sends as Invite People and `/invite` submit it (`sync.membership` on the room's lane) to a user
    /// who blocks invitations ends failed with the server's `M_INVITE_BLOCKED` after the member event read back shows no
    /// invitation; once the failure is removed from the room's lane as the window removes it after saying so
    /// (`FailedIntentDismissal`) and that user lifts the block, the same command invites them. (FabricIntegrationTests cannot link
    /// FabricAppRole; `RoomFormsCompositionTests.inviteBlockedIsReportedNotInvited` drives the app's inviter over the
    /// failed intent this test shows tuwunel producing.)
    @Test
    func invitePermissionBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let bob = try await fixture.net.server.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(server: fixture.net.server)
            let bobsRoom = try await executor.expect(CreateRoom(request: CreateRoomRequest(name: "Bob's room", preset: .privateChat)), as: bob)
                .roomId
            let alicesRoom = try await fixture.createRoom(name: "Alice's room")
            let bobSender = try AccountSender(server: fixture.net.server, account: bob)
            let key = fixture.net.account
            let block = try KeyedDocumentEdit(.invitePermission(.setDefaultAction(.block)))
            let allow = try KeyedDocumentEdit(.invitePermission(.setDefaultAction(.allow)))
            let alice = fixture.alice
            let bobBlocks = SetAccountData(
                userId: bob.userID, type: "m.invite_permission_config",
                content: JSONObject(members: [JSONObject.Member(key: "default_action", value: "block")]))
            let bobAllows = SetAccountData(userId: bob.userID, type: "m.invite_permission_config", content: JSONObject(members: []))
            let invitingBob = MembershipCommand(room: alicesRoom, action: .invite(bob.userID))

            // Act
            let outcome = try await owner.running { _ in
                let blocking = try await owner.settledOnCommits(try await owner.submit(EditSharedDocumentCommand(block), lane: block.lane))
                let refused = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                    _ = try await bobSender.send(
                        InviteUser(roomId: bobsRoom, request: InviteUserRequest(userId: alice)), scope: .account(key), options: SendOptions(trace: .random()))
                }
                let allowing = try await owner.settledOnCommits(try await owner.submit(EditSharedDocumentCommand(allow), lane: allow.lane))
                let accepted = await DirectoryScenario.failure { () async throws(NetworkFailure) in
                    _ = try await bobSender.send(
                        InviteUser(roomId: bobsRoom, request: InviteUserRequest(userId: alice)), scope: .account(key), options: SendOptions(trace: .random()))
                }
                _ = try await executor.expect(bobBlocks, as: bob)
                let blockedIntent = try await owner.submit(invitingBob, lane: .serial(.room(alicesRoom)))
                let blocked = try await owner.settledOnCommits(blockedIntent)
                let blockedReason = try await owner.terminalReason(of: blockedIntent)
                let control = IntentControl(kinds: owner.kinds)
                try await owner.write { txn throws(StoreFailure) in
                    _ = try control.cancel(blockedIntent, in: &txn)
                }
                _ = try await executor.expect(bobAllows, as: bob)
                let invited = try await owner.settledOnCommits(try await owner.submit(invitingBob, lane: .serial(.room(alicesRoom))))
                return InviteOutcome(
                    blocking: blocking, refused: refused, allowing: allowing, accepted: accepted, fabricBlocked: blocked, fabricBlockedReason: blockedReason,
                    fabricInvited: invited)
            }
            await owner.release()
            let bobOnServer = try await executor.expect(
                GetRoomStateWithKey(roomId: alicesRoom, eventType: try EventType("m.room.member"), stateKey: StateKey(bob.userID.rawValue), format: nil),
                as: fixture.net.alice)
            let bobsMembership: JSONValue? =
                if case .object(let content) = bobOnServer { content["membership"] } else { nil }

            // Assert
            #expect(outcome.blocking != .failed && outcome.blocking != .parked)
            #expect(outcome.refused == .rejected(.inviteBlocked, status: 403))
            #expect(outcome.allowing != .failed && outcome.allowing != .parked)
            #expect(outcome.accepted == nil)
            #expect(outcome.fabricBlocked == .failed)
            #expect(outcome.fabricBlockedReason == .known(.rejected(try ErrorCode("M_INVITE_BLOCKED"))))
            #expect(outcome.fabricInvited == .gone)
            #expect(bobsMembership == "invite")
        }
    }

    /// Reads every setting from Alice's store.
    private static func read(_ home: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SettingsOutcome {
        SettingsOutcome(
            packs: try ImagePacks.available(in: home, in: snapshot), guests: try RoomGuestAccess.read(of: home, in: snapshot),
            acl: try ServerACLDisplay.read(of: home, in: snapshot), invites: try InvitePermissionSetting.read(in: snapshot),
            emoji: try RecentEmojiOrder.read(in: snapshot))
    }
}

/// What the settings round trip saw.
private struct SettingsRoundTrip: Sendable {
    /// How the guest-access command and each shared-document edit settled, in submission order: a succeeded state
    /// write or edit deletes its row in the transaction that records the success, so success reads as `gone`.
    let settlements: [IntentSettlement]
    /// What the readers showed once every setting had arrived.
    let settings: SettingsOutcome
}

/// What the settings readers showed.
private struct SettingsOutcome: Sendable {
    /// The image packs offered in the home room.
    let packs: ImagePackSet
    /// The home room's guest access.
    let guests: Knowledge<RoomGuestAccess>
    /// The home room's server ACL.
    let acl: Knowledge<ServerACLDisplay>
    /// The invite setting.
    let invites: InvitePermissionSetting
    /// The emoji orders.
    let emoji: RecentEmojiOrder
}

/// What the invite-permission test saw.
private struct InviteOutcome: Sendable {
    /// How blocking ended.
    let blocking: IntentSettlement
    /// What Bob's invitation answered while blocked.
    let refused: NetworkFailure?
    /// How lifting the block ended.
    let allowing: IntentSettlement
    /// What Bob's invitation answered after.
    let accepted: NetworkFailure?
    /// How Fabric's invitation of Bob ended while he blocked invitations.
    let fabricBlocked: IntentSettlement
    /// Why it ended so.
    let fabricBlockedReason: ReasonColumn<TerminalReason>?
    /// How Fabric's invitation of Bob ended once he allowed invitations.
    let fabricInvited: IntentSettlement
}
