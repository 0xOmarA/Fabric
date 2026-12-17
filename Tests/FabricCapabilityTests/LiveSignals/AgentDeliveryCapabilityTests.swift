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
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            let account = try await app.signIn(alice).surface.account.key
            try await app.settle("the app at rest") { true }
            try await app.quit()
            let alone = try await agent.alone(after: app)
            try await alone.settle("the agent at rest with the app quit") { true }
            let postedBefore = try alone.posted()

            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent's notification") { (try? alone.posted().isEmpty) == false }
            let posted = try alone.posted()
            let notification = try #require(posted.first)
            let outcome = try await alone.click(notification)
            try await alone.settle("the click relayed to a fresh app") { !agent.launched.isEmpty }
            let launched = agent.launched

            #expect(postedBefore.isEmpty)
            #expect(posted.count == 1)
            #expect(notification.content.body.contains("Are you around?"), "\(notification.content)")
            guard case .notification(let destination) = notification.activation.destination else {
                Issue.record("the notification opens no conversation: \(notification.activation.text)")
                return
            }
            #expect(destination.account == account)
            #expect(notification.threadIdentifier.hasPrefix("fab1.\(account.rawValue).g."), "\(notification.threadIdentifier)")
            let tag = try notification.identifier.parts.storeTag
            let expected = NotificationDestination(account: account, target: destination.target, storeTag: tag)
            #expect(outcome == .activated(.url(ActivationURL(.notification(expected)))))
            #expect(launched.count == 1)
            guard case .request = launched.first else {
                Issue.record("the fresh app was launched on its last state, not on the notification: \(launched)")
                return
            }
        }
    }

    /// Signed in, Alice is online at tuwunel. With the app quit, the background agent runs alone with nobody using
    /// Fabric: its syncs (proved by its notification of Bob's message) say `set_presence=unavailable`, never `online` and
    /// never left out (which the server takes as online), and it sends no presence request of its own, so tuwunel reports
    /// her away to Bob, nio's sync applies it, and the agent never makes her look online.
    @Test func agentAloneShowsAliceAwayNeverOnline() async throws {
        try await CapabilityScenario.run { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let (app, agent) = try await scenario.launchAppWithAgent()
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest") { true }
            let whileTheAppRan = try await scenario.server.presence(of: alice.userID, as: bob.account).presence
            try await app.quit()
            let quitMark = try await app.listener.logMark()
            let alone = try await agent.alone(after: app)

            _ = try await bob.sendText("Are you around?", to: room)
            try await alone.settle("the agent synced Bob's message") { (try? alone.posted().isEmpty) == false }
            let atTuwunel = try await scenario.server.presence(of: alice.userID, as: bob.account).presence
            let atNio = try await bob.signals(in: room).presence[alice.userID]
            let agentRequests = try await app.listener.log(since: quitMark)
            let agentSyncs = agentRequests.filter { $0.path == "/_matrix/client/v3/sync" }.map { $0.query["set_presence"] ?? "(absent)" }
            let presenceRequests = agentRequests.filter { $0.path.contains("/presence/") && $0.method != "GET" }.map { "\($0.method) \($0.path)" }

            #expect(whileTheAppRan == "online")
            #expect(!agentSyncs.isEmpty)
            #expect(Set(agentSyncs) == ["unavailable"], "the agent's syncs carried set_presence \(agentSyncs)")
            #expect(presenceRequests == [], "the agent sent presence requests of its own: \(presenceRequests)")
            #expect(atTuwunel == "unavailable")
            #expect(atNio == "unavailable")
        }
    }
}
