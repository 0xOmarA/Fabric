import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Upgrading a room through the app as it ships (`room_upgrades.md`, `POST /rooms/{roomId}/upgrade`): Bob's nio client
/// makes a room on a version older than the server's default and makes Alice an admin; Alice takes Upgrade
/// Conversation… in its Settings tab and confirms. tuwunel tombstones the old room, sent by Alice and naming the new
/// one, which Bob's nio client reads, and the window shows the new room. A room already on the server's default
/// version, or an account below the tombstone's level, offers no upgrade.
///
/// Breakage (recorded 2026-11-12): the Settings tab without the Upgrade card, as it was before these tests (the
/// upgrader had no control): the app comes to rest before the tab offers it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomUpgradeControlCapabilityTests {
    /// Alice upgrades an older room: the question was destructive, tuwunel holds the tombstone from her naming the new
    /// room, Bob's nio client reads it, and the window shows the new room.
    @Test func upgradeFromSettingsReachesTuwunelAndTheWindowFollows() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await Self.olderRoom(by: bob, with: alice, adminLevel: 100, scenario: scenario)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            let tab = try await app.openSettings()

            // Act
            try await app.pressAdminAction("Upgrade Conversation…", of: tab)
            try await app.settle("the window on the new room") { session.shownRoom != nil && session.shownRoom != room }

            // Assert
            let successor = try #require(session.shownRoom)
            let tombstone = try await bob.stateHistory(in: room).all("m.room.tombstone").last
            #expect(tombstone?.sender == alice.userID)
            #expect(tombstone?.string("replacement_room") == successor.rawValue)
            #expect(app.prompts.confirmations.last?.destructive == true)
        }
    }

    /// The same older room where Alice is a Moderator (the tombstone needs Admin), and a room on the server's default
    /// version where she is admin: both show the room version, and neither offers Upgrade Conversation….
    @Test func upgradeIsNotOfferedWhereItCannotWork() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let older = try await Self.olderRoom(by: bob, with: alice, adminLevel: 50, scenario: scenario)
            let current = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Current"))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)

            // Act
            try await app.open(older)
            let olderTab = try await app.openSettings()
            try await app.settle("the older room's version card") { app.adminRowLabels(of: olderTab).contains { $0.hasPrefix("Room version") } }
            let olderButtons = app.adminButtons(of: olderTab).map(\.title)
            try await app.open(current)
            let currentTab = try await app.openSettings()
            try await app.settle("the current room's version card") { app.adminRowLabels(of: currentTab).contains { $0.hasPrefix("Room version") } }
            let currentButtons = app.adminButtons(of: currentTab).map(\.title)

            // Assert
            #expect(!olderButtons.contains("Upgrade Conversation…"))
            #expect(!currentButtons.contains("Upgrade Conversation…"))
        }
    }

    /// A room Bob's nio client creates on a stable version below the server's default, with Alice joined at `adminLevel`.
    static func olderRoom(by bob: CapabilityCounterpart, with alice: TestAccount, adminLevel: Int, scenario: CapabilityScenario) async throws -> RoomId {
        let capabilities = try await bob.request(.get, "/_matrix/client/v3/capabilities").requiring(path: "capabilities")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(capabilities.body.utf8)) as? [String: Any])
        let versions = try #require((object["capabilities"] as? [String: Any])?["m.room_versions"] as? [String: Any])
        let preferred = try #require(versions["default"] as? String)
        let available = try #require(versions["available"] as? [String: String])
        let older = try #require(
            available.filter { $0.value == "stable" && Int($0.key).map { number in Int(preferred).map { number < $0 } ?? false } == true }.keys
                .compactMap { Int($0) }.max())
        let created = try await bob.request(
            .post, "/_matrix/client/v3/createRoom",
            body: ["name": "Plans", "room_version": .string(String(older)), "invite": [.string(alice.userID.rawValue)]]
        ).requiring(path: "createRoom")
        let answer = try #require(try JSONSerialization.jsonObject(with: Data(created.body.utf8)) as? [String: Any])
        let created = try #require(answer["room_id"] as? String)
        let room = try #require(try await scenario.server.joinedRooms(of: bob.account).first { $0.rawValue == created })
        try await scenario.server.join(alice, to: room)
        if adminLevel > 0 {
            try await scenario.server.setPowerLevel(of: alice.userID, to: adminLevel, in: room, as: bob.account)
        }
        return room
    }
}
