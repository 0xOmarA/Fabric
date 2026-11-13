import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Presence through the app as it ships (PLAN W15.2; trace row CAP-presence; DC 12.1 `sync.presence`, `presence.md`;
/// DESIGN 3.3.4, C29): Alice's Show When I'm Online choice in the profile menu decides what tuwunel reports of her and
/// what nio's sync applies; Bob's presence from nio shows as the dot on the person of their one-to-one conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PresenceCapabilityTests {
    /// Signed in, Alice is online at tuwunel and the profile menu's Show When I'm Online is checked. She chooses it:
    /// tuwunel reports her offline to Bob, and nio's sync applies her offline presence.
    @Test(arguments: HomeserverKind.allCases) func presenceChoiceFromTheProfileMenuReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let before = try await scenario.server.presence(of: alice.userID, as: bob.account).presence

            // Act
            let wasChecked = try await app.chooseShowOnline()
            try await app.settle("Alice offline at tuwunel", untilAsync: {
                (try? await scenario.server.presence(of: alice.userID, as: bob.account))?.presence == "offline"
            })
            let atNio = try await bob.signals(in: room).presence[alice.userID]

            // Assert
            #expect(before == "online")
            #expect(wasChecked)
            #expect(try await scenario.server.presence(of: alice.userID, as: bob.account).presence == "offline")
            #expect(atNio == "offline")
        }
    }

    /// Bob is away in nio (`unavailable`): tuwunel reports him so to Alice, and the header of their one-to-one
    /// conversation rings his avatar (away). He comes back online and the ring fills (online).
    @Test(arguments: HomeserverKind.allCases) func presenceFromNioShowsOnTheConversationHeader(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob", members: [alice])
            try await scenario.server.markDirect(room, with: bob.user, for: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await bob.setPresence("unavailable")
            try await app.settle("Bob away on the header") { (try? app.headerPresence()) == .away }
            let awayAtTuwunel = try await scenario.server.presence(of: bob.user, as: alice).presence
            try await bob.setPresence("online")
            try await app.settle("Bob online on the header") { (try? app.headerPresence()) == .online }
            let onlineAtTuwunel = try await scenario.server.presence(of: bob.user, as: alice).presence

            // Assert
            #expect(awayAtTuwunel == "unavailable")
            #expect(onlineAtTuwunel == "online")
            #expect(try app.headerPresence() == PresenceMark.online)
        }
    }
}
