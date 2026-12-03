import AppKit
@testable import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Room Settings › Moderation's Blocked Servers through the app as it ships, on tuwunel and on Synapse (`server_acls.md`,
/// `m.room.server_acl`; DESIGN 3.18.8): Alice, the room's creator, blocks evil.example from the card; Bob, a member,
/// receives the room's `m.room.server_acl` with `deny` ["evil.example"] and `allow` ["*"], so every other server stays
/// in. Blocking her own server is refused with its sentence and the server's ACL stays as it was. (Policy servers are
/// not tested on a real server: neither tuwunel nor Synapse serves a policy server's well-known key.)
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerACLCardsCapabilityTests {
    @Test(arguments: HomeserverKind.allCases)
    func blockingAServerReachesTheServerAndAMemberAndTheOwnServerIsRefused(on homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", invite: [bob.user], members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .settings) }
            try await app.settle("Blocked Servers") { Self.button(L10n.roomAdminBlockServer(), in: window) != nil }
            app.prompts.textAnswers = [.confirmed(reason: alice.userID.server.rawValue), .confirmed(reason: "evil.example")]

            // Act
            await app.act { Self.button(L10n.roomAdminBlockServer(), in: window)?.performClick(nil) }
            try await app.settle("the own server refused") { !app.prompts.informations.isEmpty }
            let refused = app.prompts.informations
            let aclAfterOwn = try await scenario.server.state(of: room, as: alice).latest("m.room.server_acl")
            await app.act { Self.button(L10n.roomAdminBlockServer(), in: window)?.performClick(nil) }
            try await app.settle("the ACL at the server", untilAsync: {
                (try? await scenario.server.state(of: room, as: alice).latest("m.room.server_acl"))?.strings("deny") == ["evil.example"]
            })
            try await app.settle("the ACL at Bob's client", untilAsync: {
                (try? await bob.stateHistory(in: room))?.latest("m.room.server_acl")?.strings("deny") == ["evil.example"]
            })

            // Assert
            #expect(refused == [L10n.roomAdminOwnServerShutOut()])
            #expect(aclAfterOwn == nil, "the own server's block reached the server")
            let atBob = try #require(try await bob.stateHistory(in: room).latest("m.room.server_acl"))
            #expect(atBob.sender == alice.userID)
            #expect(atBob.strings("allow") == ["*"])
            #expect(app.prompts.confirmations.map(\.message) == [L10n.roomAdminBlockQuestion(server: "evil.example")])
        }
    }

    /// The button titled `title` in the open Settings tab's window cards.
    static func button(_ title: String, in window: MainWindowController) -> NSButton? {
        guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
            return nil
        }
        return tab.appendix.flatMap { [$0] + descendants(of: $0) }.compactMap { $0 as? NSButton }.first {
            $0.accessibilityLabel() == title || $0.title == title
        }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
