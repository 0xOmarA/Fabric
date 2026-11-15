import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Room Settings › Moderation's Banned People through the app as it ships, on tuwunel and on Synapse (`client-server-api`
/// banning, `POST /rooms/{roomId}/ban` and `/unban`; DESIGN 3.18.8): Alice, the room's creator, has the Settings tab
/// open; Carol, another admin, bans Bob from her own client with a reason, and the card lists him with that reason
/// without Alice doing anything. Alice's Unban on his row asks nothing; the server then holds Bob's membership as
/// `leave` from Alice, Carol's nio client receives that leave, and the row leaves the card.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BannedPeopleCapabilityTests {
    @Test(arguments: HomeserverKind.allCases)
    func aBanArrivesInBannedPeopleAndUnbanReachesTheServerAndAnotherAdmin(on homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(
                as: alice, CapabilityRoomSetup(name: "Plans", invite: [carol.user], members: [carol.account], membersAreAdmins: true))
            try await scenario.server.invite(bob.user, to: room, as: alice)
            _ = try await bob.join(room.rawValue)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .settings) }
            try await app.settle("Banned People saying no one is banned") {
                Self.card(of: window).map { Self.words(in: $0).contains(L10n.roomAdminNoOneBanned()) } ?? false
            }

            // Act
            let banned = try await carol.request(
                .post, "/_matrix/client/v3/rooms/\(room.rawValue)/ban", body: ["user_id": .string(bob.user.rawValue), "reason": "spam"])
            try await app.settle("Bob's row in Banned People") { Self.row(of: bob.user, in: window) != nil }
            let row = try #require(Self.row(of: bob.user, in: window))
            let spoken = row.accessibilityLabel() ?? ""
            await app.act { row.button?.performClick(nil) }
            try await app.settle("Bob unbanned at the server", untilAsync: {
                (try? await scenario.server.membership(of: bob.user, in: room, as: alice))?.string("membership") == "leave"
            })
            try await app.settle("Bob's row gone from Banned People") { Self.row(of: bob.user, in: window) == nil }

            // Assert
            #expect(banned.status == 200, "\(banned.body)")
            #expect(spoken.hasSuffix(", reason: spam"), "\(spoken)")
            let member = try #require(try await scenario.server.membership(of: bob.user, in: room, as: alice))
            #expect(member.sender == alice.userID)
            let atCarol = try await carol.memberEvents(of: bob.user, in: room)
            #expect(atCarol.map(\.membership).suffix(2) == ["ban", "leave"], "\(atCarol.map(\.membership))")
            #expect(app.prompts.confirmations.isEmpty && app.prompts.reasonQuestions.isEmpty, "Unban asked a question")
        }
    }

    /// The Banned People card of the open Settings tab.
    static func card(of window: MainWindowController) -> SettingsCardView? {
        guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
            return nil
        }
        return tab.appendix.flatMap { [$0] + descendants(of: $0) }.compactMap { $0 as? SettingsCardView }.first {
            $0.accessibilityLabel() == L10n.roomAdminBannedTitle()
        }
    }

    /// The Banned People row of `user`: the row whose sentence names them by name or user ID.
    static func row(of user: UserId, in window: MainWindowController) -> SettingsPersonRowView? {
        guard let card = card(of: window) else {
            return nil
        }
        let local = String(user.rawValue.dropFirst().prefix { $0 != ":" })
        return descendants(of: card).compactMap { $0 as? SettingsPersonRowView }.first {
            let spoken = $0.accessibilityLabel() ?? ""
            return spoken.hasPrefix(user.rawValue) || spoken.lowercased().hasPrefix(local.lowercased())
        }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The words of `view`'s labels.
    static func words(in view: NSView) -> [String] {
        descendants(of: view).compactMap { ($0 as? NSTextField)?.stringValue }
    }
}
