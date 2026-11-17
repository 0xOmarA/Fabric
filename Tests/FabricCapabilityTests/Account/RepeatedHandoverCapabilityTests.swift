import FabricCore
import FabricJSON
import FabricNotify
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// One life of the background part through several take-overs (EI 1.10, PN 1.3.5; row A10): the app quits and the
/// agent takes the account over, refreshes the token the app last held and syncs; the app is launched again and takes it
/// back; and so three times, with the server's `Date` doubled, single and then absent, as row A10's rounds have it. After
/// each take-over the agent, the same process each time, must still carry new messages: Bob's message of that round is
/// posted as the agent's notification. tuwunel issues hour-long access tokens with refresh tokens and the listener
/// states 40 s, so every refresh is the proactive one at half the stated life.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RepeatedHandoverCapabilityTests {
    /// The rounds' `Date` shapes, in row A10's order.
    static let rounds: [DateShape] = [.repeated, .single, .absent]

    /// Three take-overs in one life of the agent: after each, the agent refreshes the app's last token before that
    /// token's stated life ends and posts the notification of Bob's message of the round.
    @Test func theAgentCarriesMessagesAfterEveryTakeOverInOneLife() async throws {
        try await CapabilityScenario.run(configuration: ProactiveTokenRefreshCapabilityTests.configuration) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let launched = try await scenario.launchAppWithAgent()
            var app = launched.app
            let agent = launched.agent
            let listener = app.listener
            try await listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            _ = try await listener.addRule(.exactPath(ProactiveTokenRefreshCapabilityTests.refreshPath), .record)
            _ = try await listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/(login|refresh)$"),
                .rewrite([.set(path: "expires_in_ms", value: ProactiveTokenRefreshCapabilityTests.statedLifetime)]))
            _ = try await app.signIn(alice)
            try await app.settle("the app at rest after signing in") { true }
            var refreshed: [Bool] = []
            var carried: [String] = []
            var agents: Set<ObjectIdentifier> = []

            // Act
            for (index, shape) in Self.rounds.enumerated() {
                try await listener.setProfiles(shape.profiles)
                let quitMark = try await listener.logMark()
                try await app.quit()
                let alone = try await agent.alone(after: app)
                agents.insert(ObjectIdentifier(agent))
                let refresh = try await ProactiveTokenRefreshCapabilityTests.advanceUntilRefresh(
                    scenario.server, listener, clock: agent.time, since: quitMark,
                    before: agent.time.continuous.now.offset + ProactiveTokenRefreshCapabilityTests.lifetime)
                refreshed.append(refresh != nil)
                let words = "round \(index + 1), the Date \(shape.rawValue)"
                _ = try await bob.sendText(words, to: room)
                try await alone.settle("the agent's notification of “\(words)”") {
                    (try? alone.posted().contains { $0.content.body.contains(words) }) == true
                }
                if (try? alone.posted().contains { $0.content.body.contains(words) }) == true {
                    carried.append(words)
                }
                guard index < Self.rounds.count - 1 else {
                    break
                }
                app = try await scenario.relaunchApp(after: app, leaving: alone, calls: RefusingCallMedia())
                let relaunched = app
                try await relaunched.settle("Alice's account shown again") { (try? relaunched.session) != nil }
            }

            // Assert
            #expect(agents.count == 1)
            #expect(refreshed == [true, true, true], "the agent refreshed after each take-over: \(refreshed)")
            #expect(carried == Self.rounds.enumerated().map { "round \($0.offset + 1), the Date \($0.element.rawValue)" })
        }
    }
}
