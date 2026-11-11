import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The live signals the agent carries while the app is quit (PLAN W15.2; trace row CAP-notifications; PN 1.2.4, 1.8.6,
/// 1.8.7; DC 6.3 step 2): the app composed from its shipping root signs Alice in on a Mac whose launchd starts the
/// agent composed from its own root, then quits; the agent takes Alice's account over, syncs, posts the notification
/// of the message Bob sends from nio, relays its click to a fresh app, and never makes Alice look online.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AgentDeliveryCapabilityTests {
    /// With the app quit, Bob's message from nio is posted by the agent's presenter: its body carries Bob's words and
    /// its destination Alice's account; a click on it goes through the agent's response router, which activates the
    /// notification's own destination, to the activation relay, which launches one fresh app on that request (not on
    /// its last state).
    @Test func notificationFromNioIsDeliveredByTheAgentWhileTheAppIsQuit() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            let account = try await app.signIn(alice).surface.account.key
            try await app.settle("the app at rest") { true }
            try await app.quit()
            let alone = try await agent.alone(on: scenario.server)
            try await alone.settle("the agent at rest with the app quit") { true }
            let postedBefore = try alone.posted()

            // Act
            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent's notification") { (try? alone.posted().isEmpty) == false }
            let posted = try alone.posted()
            let notification = try #require(posted.first)
            let outcome = try await alone.click(notification)
            try await alone.settle("the click relayed to a fresh app") { !agent.launched.isEmpty }
            let launched = agent.launched

            // Assert
            #expect(postedBefore.isEmpty)
            #expect(posted.count == 1)
            #expect(notification.content.body.contains("Are you around?"), "\(notification.content)")
            guard case .notification(let destination) = notification.activation.destination else {
                Issue.record("the notification opens no conversation: \(notification.activation.text)")
                return
            }
            #expect(destination.account == account)
            #expect(notification.threadIdentifier.hasPrefix("fab1.\(account.rawValue).g."), "\(notification.threadIdentifier)")
            #expect(outcome == .activated(.url(notification.activation)))
            #expect(launched.count == 1)
            guard case .request = launched.first else {
                Issue.record("the fresh app was launched on its last state, not on the notification: \(launched)")
                return
            }
        }
    }

    /// Signed in, Alice is online at tuwunel. With the app quit, the agent's sync (proved by its notification of Bob's
    /// message) sends `set_presence=offline`, never `online`: tuwunel reports her offline to Bob and nio's sync applies
    /// it, so the agent running in the background never makes her look online.
    @Test func agentSyncNeverPublishesAliceOnline() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let whileTheAppRan = try await scenario.server.presence(of: alice.userID, as: bob.account).presence
            try await app.quit()
            let alone = try await agent.alone(on: scenario.server)

            // Act
            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent synced Bob's message") { (try? alone.posted().isEmpty) == false }
            let atTuwunel = try await scenario.server.presence(of: alice.userID, as: bob.account).presence
            let atNio = try await bob.signals(in: room).presence[alice.userID]

            // Assert
            #expect(whileTheAppRan == "online")
            #expect(atTuwunel == "offline")
            #expect(atNio == "offline")
        }
    }
}
