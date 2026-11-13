import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The proactive token refresh of the app and its agent as they ship (EI 1.10, PN 1.3.5), with 40 s access tokens and
/// refresh tokens from tuwunel, through a listener that stands for an intermediary stamping its own `Date` before the
/// server's (`ProxyProfile.repeatedDate`), as the recording proxy of acceptance row A10 does. Each answer then reaches the
/// app with a `Date` value holding two dates; read as one date it is none, every token would be stored without a
/// schedule, and nothing would refresh until a request was refused.
///
/// tuwunel's lifetimes run on real time, and a loaded Mac can spend more than 40 real seconds on the test, so tuwunel
/// issues hour-long access tokens with refresh tokens and the listener states 40 s in every login and refresh answer
/// (`expires_in_ms`). It also expires each access token on its virtual clock (`FaultProxy.expireAccessToken`), at the
/// latest instant the token can have been issued plus 40 s: a request carrying it from then on is answered 401
/// `M_UNKNOWN_TOKEN` with `soft_logout`, as tuwunel answers an expired token. The answers' `Date` comes from the same
/// virtual clock, which the time line moves with the compositions' clocks, so nothing depends on real time.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProactiveTokenRefreshCapabilityTests {
    /// The access tokens' lifetime.
    static let lifetime = Duration.seconds(40)
    /// `lifetime` as the listener states it in login and refresh answers, `expires_in_ms`.
    static let statedLifetime: JSONValue = 40_000
    /// tuwunel issuing refresh tokens with hour-long access tokens (the listener states `lifetime`), no reuse grace.
    static let configuration = ServerConfiguration(
        tokens: .shortLived(access: .seconds(3_600), refresh: .seconds(7_200), grace: .zero, expiredRefresh: .softLogout))
    /// The refresh endpoint.
    static let refreshPath = "/_matrix/client/v3/refresh"

    /// Alice signs in to the app, which has its agent standing by. The app refreshes the login's token once, at half its
    /// lifetime and before it expires; the app quits and the agent takes the account over with the app's last token,
    /// which it refreshes once, again at half its lifetime and before it expires: two refreshes in all by then, each
    /// answered. Throughout, and five seconds past the second expiry, the server refuses no request for its token and no
    /// refresh token (tuwunel allows no reuse, so a refresh token presented twice would be refused).
    @Test func appAndAgentRefreshAtHalfLifeBehindAnIntermediaryThatRepeatsDate() async throws {
        try await CapabilityScenario.run(configuration: Self.configuration) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, agent) = try await scenario.launchAppWithAgent()
            let listener = app.listener
            try await listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            try await listener.setProfiles([.repeatedDate])
            _ = try await listener.addRule(.exactPath(Self.refreshPath), .record)
            _ = try await listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/(login|refresh)$"),
                .rewrite([.set(path: "expires_in_ms", value: Self.statedLifetime)]))
            let signInStarted = app.time.continuous.now.offset
            _ = try await app.signIn(alice)
            let login = try #require(try await listener.log().compactMap(\.accessToken).first)
            let loginExpires = signInStarted + Self.lifetime
            try await listener.expireAccessToken(login, after: loginExpires - app.time.continuous.now.offset, logout: .soft)

            // Act
            guard let appRefresh = try await Self.advanceUntilRefresh(scenario.server, listener, clock: app.time, before: loginExpires),
                let handed = try await Self.refreshedTokens(listener).last
            else {
                try await scenario.server.timeline.advance(by: loginExpires + .seconds(5) - app.time.continuous.now.offset)
                let refused = try await listener.log().filter { $0.status == 401 && $0.accessToken != nil }.map { "\($0.method) \($0.path)" }
                Issue.record("the app made no refresh before its login's token expired; refused once it had: \(refused)")
                return
            }
            let quitAt = app.time.continuous.now.offset
            try await app.quit()
            let quitMark = try await listener.logMark()
            _ = try await agent.alone(after: app)
            let handedExpires = appRefresh.issuedNoEarlierThan + Self.lifetime
            try await listener.expireAccessToken(handed, after: handedExpires - agent.time.continuous.now.offset, logout: .soft)
            let agentRefresh = try await Self.advanceUntilRefresh(scenario.server, listener, clock: agent.time, before: handedExpires)
            let refreshes = try await listener.finishedLog(where: { $0.path == Self.refreshPath })
            try await scenario.server.timeline.advance(by: max(.zero, handedExpires + .seconds(5) - agent.time.continuous.now.offset))
            let log = try await listener.log()
            let agentTokens = try await listener.log(since: quitMark).compactMap(\.accessToken)

            // Assert
            let refused = log.filter { $0.status == 401 && ($0.accessToken != nil || $0.path == Self.refreshPath) }
            #expect(appRefresh.issuedNoEarlierThan - signInStarted >= Self.lifetime / 2 - .seconds(1))
            #expect(agentRefresh != nil, "the agent made no refresh before the app's last token expired")
            let readings =
                "sign-in at \(signInStarted), app's refresh in the second after \(appRefresh.issuedNoEarlierThan), quit at \(quitAt), "
                + "agent's refresh in the second after \(String(describing: agentRefresh?.issuedNoEarlierThan)), refreshes at log entries "
                + "\(refreshes.map(\.index))"
            let agentAtHalfLife = agentRefresh.map { $0.issuedNoEarlierThan >= appRefresh.issuedNoEarlierThan + Self.lifetime / 2 - .seconds(1) }
            #expect(agentAtHalfLife ?? false, "the agent refreshed before half the handed token's lifetime: \(readings)")
            #expect(refreshes.map(\.status) == [200, 200])
            #expect(agentTokens.first == handed, "the agent did not start with the token the app last received")
            #expect(!agentTokens.contains(login))
            #expect(refused.map { "\($0.method) \($0.path)" } == [])
        }
    }

    /// The access tokens the refreshes through `listener` issued, oldest first, from the answers its `record` rule kept.
    static func refreshedTokens(_ listener: FaultProxy) async throws -> [String] {
        try await listener.recordedResponses().filter { $0.path == refreshPath && $0.status == 200 }.map { answer in
            try JSONDocument.parse(Array(answer.body.utf8)).root.decode(String.self, at: "access_token")
        }
    }

    /// A refresh the listener answered, and the clock reading before the one-second step it came in: the new token was
    /// issued no earlier than that.
    struct SeenRefresh {
        /// The continuous clock's offset before the step.
        let issuedNoEarlierThan: Duration
    }

    /// Moves the time line a second at a time until the listener has answered one more `POST /refresh` than when it
    /// started, or until one second before `deadline` on `clock`'s continuous clock; `nil` when no refresh came by then.
    static func advanceUntilRefresh(
        _ server: CapabilityServer, _ listener: FaultProxy, clock: ManualTimeSource, before deadline: Duration
    ) async throws -> SeenRefresh? {
        let mark = try await listener.logMark()
        while clock.continuous.now.offset + .seconds(1) < deadline {
            let before = clock.continuous.now.offset
            try await server.timeline.advance(by: .seconds(1))
            if try await listener.finishedLog(since: mark, where: { $0.path == refreshPath }).contains(where: { $0.status == 200 }) {
                return SeenRefresh(issuedNoEarlierThan: before)
            }
        }
        return nil
    }
}
