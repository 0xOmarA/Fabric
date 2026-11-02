import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Room Settings' Permissions, addresses, directory listing, server ACL and policy server through the production
/// composition (W12.2, W14.10; R041, R053, R056, R059, owner decision 2): each change is refused before queueing where
/// the room's rules or the server forbid it, and recorded as its command otherwise.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsAdminCompositionTests {
    /// Carol, a member of the scene's crowded rooms.
    static let carol = try! UserId("@carol:fabric.test")
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
    /// The room's address.
    static let alias = try! RoomAlias("#plans:fabric.test")

    /// The payloads of the account's shared-document edits.
    static func edits(_ open: OpenWindow, count: Int) async throws -> [SharedDocumentEdit] {
        try await open.payloads(of: SharedDocumentEditKind<UserDocuments>.self, count: count).map(\.edit.edit)
    }

    /// Promoting Carol to moderator queues the one power-level edit; giving her more than the account's own level is
    /// refused with nothing queued.
    @Test func promoteMemberToModeratorQueuesThePowerLevelEditAndAGrantAboveOwnIsRefused() async throws {
        // Arrange
        let moderator = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":50}}"#)
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [moderator]])
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let above = await settings.setLevel(.user(Self.carol), to: try PowerLevel(51), in: room)
        let promoted = await settings.setLevel(.user(Self.carol), to: try PowerLevel(50), in: room)
        let edits = try await Self.edits(open, count: 1)
        await open.close()

        // Assert
        #expect(above == .refused(.permissions(.aboveGrantCeiling(50))))
        guard case .queued = promoted else {
            Issue.record("the promotion was \(promoted)")
            return
        }
        #expect(edits == [.powerLevels(room, .setUser(Self.carol, try PowerLevel(50)), .none)])
    }

    /// Publishing and removing an address queue `publishAlias` and `removeAlias` (`PUT` and `DELETE
    /// /directory/room/{alias}`) through the production composition, and removing the room's main address first queues
    /// the edit that clears it from `m.room.canonical_alias`.
    @Test func publishAndRemoveAliasQueueTheDirectoryRequestsAndClearTheMainAddress() async throws {
        // Arrange
        let canonical = SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#plans:fabric.test"}"##)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower, canonical]])
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let published = await settings.publish(Self.alias, in: room)
        let removed = await settings.removeAlias(Self.alias, from: room)
        let admins = try await open.payloads(of: RoomAdminKind.self, count: 2).map(\.command.action)
        let edits = try await Self.edits(open, count: 1)
        await open.close()

        // Assert
        guard case .queued = published, case .queued = removed else {
            Issue.record("publishing was \(published), removing \(removed)")
            return
        }
        #expect(admins == [.publishAlias(Self.alias, room: room), .removeAlias(Self.alias, room: room)])
        #expect(edits == [.canonicalAlias(room, .clearMain)])
    }

    /// Making an address that points at another room the main address is refused before queueing, an address that
    /// points here is queued, and the directory listing is read and set through the server's directory endpoints.
    @Test func aliasNotPointingAtTheRoomIsRefusedAndTheDirectoryListingIsSet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.ownPower]])
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/directory/room/#elsewhere:fabric.test", status: 200, body: #"{"room_id":"!other:fabric.test","servers":["fabric.test"]}"#)
        transport.answer(.get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200, body: #"{"room_id":"!room0:fabric.test","servers":["fabric.test"]}"#)
        transport.answer(.get, "/_matrix/client/v3/directory/list/room/!room0:fabric.test", status: 200, body: #"{"visibility":"private"}"#)
        let settings = open.session.surface.admin.roomSettings
        let room = open.rooms[0]

        // Act
        let elsewhere = await settings.editAddresses(.setMain(try RoomAlias("#elsewhere:fabric.test")), in: room)
        let here = await settings.editAddresses(.setMain(Self.alias), in: room)
        let visibility = await settings.directoryVisibility(of: room)
        let listed = await settings.setDirectoryVisibility(.listed, of: room)
        let edits = try await Self.edits(open, count: 1)
        let admins = try await open.payloads(of: RoomAdminKind.self, count: 1).map(\.command.action)
        await open.close()

        // Assert
        #expect(elsewhere == .refused(.addresses(.notThisRoom(try RoomAlias("#elsewhere:fabric.test")))))
        #expect(edits == [.canonicalAlias(room, .setMain(Self.alias))])
        #expect(visibility == .success(.unlisted))
        guard case .queued = listed, case .queued = here else {
            Issue.record("the listing was \(listed), the address \(here)")
            return
        }
        #expect(admins == [.setDirectoryVisibility(room, .listed)])
    }

    /// Blocking a server queues the guarded ACL edit; blocking the account's own server is refused with nothing queued,
    /// and a member below the ACL's level is refused.
    @Test func blockServerQueuesTheGuardedEditAndOwnServerIsNeverBlocked() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [Self.ownPower]])
        let settings = open.session.surface.admin.roomSettings
        let evil = try ACLPattern("evil.example")

        // Act
        let own = await settings.editServerACL(.add(.deny, try ACLPattern("fabric.test")), in: open.rooms[0])
        let member = await settings.editServerACL(.add(.deny, evil), in: open.rooms[1])
        let blocked = await settings.editServerACL(.add(.deny, evil), in: open.rooms[0])
        let edits = try await Self.edits(open, count: 1)
        await open.close()

        // Assert
        #expect(own == .refused(.serverACL(.wouldShutOutOwnServer(try ServerName("fabric.test")))))
        guard case .refused(.serverACL(.denied)) = member, case .queued = blocked else {
            Issue.record("the member's edit was \(member), the admin's \(blocked)")
            return
        }
        #expect(edits == [.serverACL(open.rooms[0], .add(.deny, evil), ServerACLGuard(keeping: try ServerName("fabric.test")))])
    }

    /// The policy server row is absent before v1.18, read-only for a member and changeable for an admin; naming a server
    /// none of whose users has joined is refused, and Remove writes `m.room.policy` with empty content at once.
    @Test func policyServerFollowsTheServerVersionAndPowerAndRemovesAtOnce() async throws {
        // Arrange
        let facts = try MediaEndpointCompositionTests.facts(versions: ["v1.18"])
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [Self.ownPower]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        let settings = open.session.surface.admin.roomSettings
        let older = AccountCapabilities(access: .member, versions: .known(SupportedVersions(versions: ["v1.17"])))
        let current = AccountCapabilities(access: .member, versions: facts.versions)
        let offer = PolicyServerOffer(server: try ServerName("policy.example"), ed25519Key: "KEY")

        // Act
        let unsupported = await settings.policyServer(of: open.rooms[0], capabilities: older)
        let admin = await settings.policyServer(of: open.rooms[0], capabilities: current)
        let member = await settings.policyServer(of: open.rooms[1], capabilities: current)
        let absentServer = await settings.setPolicyServer(offer, in: open.rooms[0])
        let removed = await settings.removePolicyServer(in: open.rooms[0])
        let commands = try await open.payloads(of: SetStateKind.self, count: 1).map(\.command)
        await open.close()

        // Assert
        #expect(unsupported == .notSupported)
        #expect(admin == .supported(PolicyServerState(current: .none, change: .changeable)))
        #expect(member == .supported(PolicyServerState(current: .none, change: .readOnly)))
        #expect(absentServer == .refused(.policyServerHasNoMember(try ServerName("policy.example"))))
        guard case .queued = removed else {
            Issue.record("the removal was \(removed)")
            return
        }
        #expect(commands.map(\.eventType.rawValue) == ["m.room.policy"])
        #expect(commands.map(\.content) == [JSONObject()])
    }

    /// Naming a policy server one of whose users has joined the room queues `m.room.policy` on the room's lane with the
    /// server as `via` and the key it published as `public_keys.ed25519` (`m.room.policy.yaml`, owner decision 2).
    @Test func setPolicyServerWithAJoinedUserQueuesThePolicyEventWithItsViaAndKey() async throws {
        // Arrange
        let guarded = try RoomId("!guarded:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join(
                [SceneRoom(room: guarded, name: "Guarded", others: [try UserId("@bot:policy.example")], state: [Self.ownPower])], in: account.key)
        }
        let offer = PolicyServerOffer(server: try ServerName("policy.example"), ed25519Key: "KEY")

        // Act
        let set = await open.session.surface.admin.roomSettings.setPolicyServer(offer, in: guarded)
        guard case .queued = set else {
            Issue.record("naming the policy server was \(set)")
            await open.close()
            return
        }
        let commands = try await open.payloads(of: SetStateKind.self, count: 1).map(\.command)
        await open.close()

        // Assert
        #expect(commands.map(\.room) == [guarded])
        #expect(commands.map(\.eventType.rawValue) == ["m.room.policy"])
        #expect(commands.map(\.stateKey.rawValue) == [""])
        #expect(commands.map(\.content) == [["via": "policy.example", "public_keys": ["ed25519": "KEY"]]])
    }

    /// A member below the `m.room.canonical_alias` level is refused a main address before anything is resolved or
    /// queued, though the address points at the room.
    @Test func mainAddressBelowTheCanonicalAliasLevelIsRefusedBeforeQueueing() async throws {
        // Arrange
        let member = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100}}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [member]])
        open.scene.transport.answer(.get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200, body: #"{"room_id":"!room0:fabric.test","servers":["fabric.test"]}"#)
        let settings = open.session.surface.admin.roomSettings

        // Act
        let outcome = await settings.editAddresses(.setMain(Self.alias), in: open.rooms[0])
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        guard case .refused(.addresses(.denied(.belowLevel(let required)))) = outcome else {
            Issue.record("the member's address edit was \(outcome)")
            return
        }
        #expect(required.level == 50)
        #expect(!kinds.contains(SharedDocumentEditKind<UserDocuments>.id.rawValue))
    }
}
