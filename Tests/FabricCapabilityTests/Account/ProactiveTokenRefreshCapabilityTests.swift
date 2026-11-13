import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The proactive token refresh of the app and its agent as they ship (EI 1.10, PN 1.3.5), with 40 s access tokens and
/// refresh tokens from tuwunel, through a listener whose answers carry a `Date` no client can read as one: either twice
/// (`ProxyProfile.repeatedDate`, an intermediary stamping its own before the server's, as the recording proxy of
/// acceptance row A10 does) or not at all (`ProxyProfile.noDate`). Read as one date, a repeated `Date` is none, and
/// without the homeserver's clock every token would be stored without a schedule and refreshed only after a refusal.
///
/// tuwunel's lifetimes run on real time, and a loaded Mac can spend more than 40 real seconds on the test, so tuwunel
/// issues hour-long access tokens with refresh tokens and the listener states 40 s in every login and refresh answer
/// (`expires_in_ms`). It also expires each access token on its virtual clock (`FaultProxy.expireAccessToken`), at the
/// latest instant the token can have been issued plus 40 s: a request carrying it from then on is answered 401
/// `M_UNKNOWN_TOKEN` with `soft_logout`, as tuwunel answers an expired token. A repeated `Date` comes from the same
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

    /// Alice signs in to the app, which has its agent standing by, and the app refreshes the login's token once at half
    /// its lifetime. The app quits and the agent takes the account over with the app's last token: with a repeated `Date`
    /// the stored schedule makes it refresh that token at half its lifetime; with none, the agent never saw when that
    /// token arrived, so it refreshes it once at its first quiet moment after taking over. Either way it refreshes its own
    /// new token at half that token's lifetime. Every refresh comes before its token expires, each is answered, and five
    /// seconds past the last expiry the server has refused no request for its token and no refresh token (tuwunel allows
    /// no reuse, so a refresh token presented twice would be refused).
    @Test(arguments: DateShape.allCases)
    func appAndAgentRefreshBeforeExpiryWithoutAReadableDate(_ shape: DateShape) async throws {
        try await CapabilityScenario.run(configuration: Self.configuration) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, agent) = try await scenario.launchAppWithAgent()
            let listener = app.listener
            try await listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            try await listener.setProfiles([shape.profile])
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
            guard
                let appRefresh = try await Self.advanceUntilRefresh(
                    scenario.server, listener, clock: app.time, since: try await listener.logMark(), before: loginExpires),
                let handed = try await Self.refreshedTokens(listener).last
            else {
                try await Self.recordRefusals(after: loginExpires, scenario.server, listener, clock: app.time, who: "the app")
                return
            }
            let quitAt = app.time.continuous.now.offset
            let quitMark = try await listener.logMark()
            try await app.quit()
            _ = try await agent.alone(after: app)
            let handedExpires = appRefresh.issuedNoEarlierThan + Self.lifetime
            try await listener.expireAccessToken(handed, after: handedExpires - agent.time.continuous.now.offset, logout: .soft)
            guard
                let agentRefresh = try await Self.advanceUntilRefresh(
                    scenario.server, listener, clock: agent.time, since: quitMark, from: quitAt, before: handedExpires),
                let own = try await Self.refreshedTokens(listener).last
            else {
                try await Self.recordRefusals(after: handedExpires, scenario.server, listener, clock: agent.time, who: "the agent")
                return
            }
            let ownExpires = agentRefresh.issuedNoEarlierThan + Self.lifetime
            try await listener.expireAccessToken(own, after: ownExpires - agent.time.continuous.now.offset, logout: .soft)
            let agentAgain = try await Self.advanceUntilRefresh(
                scenario.server, listener, clock: agent.time, since: try await listener.logMark(), before: ownExpires)
            let refreshes = try await listener.finishedLog(where: { $0.path == Self.refreshPath })
            try await scenario.server.timeline.advance(by: max(.zero, ownExpires + .seconds(5) - agent.time.continuous.now.offset))
            let log = try await listener.log()
            let agentTokens = try await listener.log(since: quitMark).compactMap(\.accessToken)

            // Assert
            let readings =
                "sign-in at \(signInStarted), app's refresh in the second after \(appRefresh.issuedNoEarlierThan), quit at \(quitAt), "
                + "agent's refreshes in the seconds after \(agentRefresh.issuedNoEarlierThan) and "
                + "\(String(describing: agentAgain?.issuedNoEarlierThan)), refreshes at log entries \(refreshes.map(\.index))"
            let refused = log.filter { $0.status == 401 && ($0.accessToken != nil || $0.path == Self.refreshPath) }
            #expect(appRefresh.issuedNoEarlierThan - signInStarted >= Self.lifetime / 2 - .seconds(1), "\(readings)")
            switch shape {
            case .repeated:
                #expect(agentRefresh.issuedNoEarlierThan >= appRefresh.issuedNoEarlierThan + Self.lifetime / 2 - .seconds(1), "\(readings)")
            case .absent:
                #expect(agentRefresh.issuedNoEarlierThan <= quitAt + .seconds(5), "\(readings)")
            }
            #expect(agentAgain.map { $0.issuedNoEarlierThan >= agentRefresh.issuedNoEarlierThan + Self.lifetime / 2 - .seconds(1) } ?? false, "\(readings)")
            #expect(refreshes.map(\.status) == [200, 200, 200])
            #expect(agentTokens.first == handed, "the agent did not start with the token the app last received")
            #expect(!agentTokens.contains(login))
            #expect(refused.map { "\($0.method) \($0.path)" } == [])
        }
    }

    /// Moves the time line five seconds past `expiry` and records that `who` made no refresh before it, with the requests
    /// the server refused once the token had expired.
    static func recordRefusals(
        after expiry: Duration, _ server: CapabilityServer, _ listener: FaultProxy, clock: ManualTimeSource, who: String
    ) async throws {
        try await server.timeline.advance(by: max(.zero, expiry + .seconds(5) - clock.continuous.now.offset))
        let refused = try await listener.log().filter { $0.status == 401 && $0.accessToken != nil }.map { "\($0.method) \($0.path)" }
        Issue.record("\(who) made no refresh before its token expired; refused once it had: \(refused)")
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

    /// The first `POST /refresh` the listener answered after log position `mark`: one already answered (the agent may take
    /// the account over and refresh while the app's quit settles) counts from `start` (`clock`'s reading when `mark` was
    /// taken, now when none is given); otherwise the time line moves a second at a time until one comes, or until one
    /// second before `deadline` on `clock`'s continuous clock, and `nil` when none came by then.
    static func advanceUntilRefresh(
        _ server: CapabilityServer, _ listener: FaultProxy, clock: ManualTimeSource, since mark: Int, from start: Duration? = nil,
        before deadline: Duration
    ) async throws -> SeenRefresh? {
        var before = start ?? clock.continuous.now.offset
        while true {
            if try await listener.finishedLog(since: mark, where: { $0.path == refreshPath }).contains(where: { $0.status == 200 }) {
                return SeenRefresh(issuedNoEarlierThan: before)
            }
            guard clock.continuous.now.offset + .seconds(1) < deadline else {
                return nil
            }
            before = clock.continuous.now.offset
            try await server.timeline.advance(by: .seconds(1))
        }
    }
}

/// How the listener's answers carry the homeserver's `Date`.
enum DateShape: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Twice, joined by a comma: an intermediary's before the server's.
    case repeated
    /// Not at all.
    case absent

    /// The listener's profile for it.
    var profile: ProxyProfile {
        switch self {
        case .repeated: .repeatedDate
        case .absent: .noDate
        }
    }

    /// The case name, so a failing case says which it was.
    var testDescription: String { rawValue }
}
