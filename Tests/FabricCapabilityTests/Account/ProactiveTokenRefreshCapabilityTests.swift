import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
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
    /// How long after a token's expiry the app surely made a request with it: the next long poll, at most 30 s on.
    static let afterExpiry = Duration.seconds(40)

    /// Alice signs in to the app, which has its agent standing by, and the app refreshes the login's token once at half
    /// its lifetime. The app quits and the agent takes the account over with the app's last token, which it refreshes at
    /// half its lifetime, then its own new token at half that token's lifetime. With a repeated `Date` the schedules are
    /// on the server's clock; with none, on the Mac's standing in for it, which the app and the agent read alike. Every refresh comes before its token expires, each is answered, and five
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
            try await listener.setProfiles(shape.profiles)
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
            #expect(agentRefresh.issuedNoEarlierThan >= appRefresh.issuedNoEarlierThan + Self.lifetime / 2 - .seconds(1), "\(readings)")
            #expect(agentAgain.map { $0.issuedNoEarlierThan >= agentRefresh.issuedNoEarlierThan + Self.lifetime / 2 - .seconds(1) } ?? false, "\(readings)")
            #expect(refreshes.map(\.status) == [200, 200, 200])
            #expect(agentTokens.first == handed, "the agent did not start with the token the app last received")
            #expect(!agentTokens.contains(login))
            #expect(refused.map { "\($0.method) \($0.path)" } == [])
        }
    }

    /// A signed-in app left alone for ten minutes refreshes its 40 s token at every half-life, whatever the `Date` is
    /// like: about 30 refreshes, 180 an hour, and the server refuses nothing (every token is expired by the listener at
    /// the end of its lifetime, so a late refresh would show as a refusal).
    @Test(arguments: DateShape.allCases)
    func anIdleAppRefreshesAtEveryHalfLife(_ shape: DateShape) async throws {
        try await CapabilityScenario.run(configuration: Self.configuration) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let listener = app.listener
            try await listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            try await listener.setProfiles(shape.profiles)
            _ = try await listener.addRule(.exactPath(Self.refreshPath), .record)
            _ = try await listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/(login|refresh)$"),
                .rewrite([.set(path: "expires_in_ms", value: Self.statedLifetime)]))
            _ = try await app.signIn(alice)
            let mark = try await listener.logMark()

            // Act
            var expiring = Set<String>()
            for _ in 0..<60 {
                for token in try await listener.log().compactMap(\.accessToken) where expiring.insert(token).inserted {
                    try await listener.expireAccessToken(token, after: Self.lifetime - .seconds(1), logout: .soft)
                }
                try await scenario.server.timeline.advance(by: .seconds(10))
            }
            let entries = try await listener.finishedLog(since: mark, where: { $0.path == Self.refreshPath || $0.status == 401 })

            // Assert
            let refreshes = entries.filter { $0.path == Self.refreshPath && $0.status == 200 }.count
            let refused = entries.filter { $0.status == 401 && $0.accessToken != nil }.map { "\($0.method) \($0.path)" }
            #expect((28...31).contains(refreshes), "\(refreshes) refreshes in ten minutes with the Date \(shape.rawValue)")
            #expect(refused == [])
        }
    }

    /// The server refuses the proactive refresh at half-life, with 401 and `soft_logout` as tuwunel does or with 403
    /// `M_FORBIDDEN` and no `soft_logout` as Synapse does. That refresh token can never succeed: no refresh request
    /// follows the refused one, the app goes on with the access token while it works (no request is refused before its
    /// lifetime ends), at most one `whoami` checks it, and once the listener expired it the next request ends the session
    /// softly.
    @Test(arguments: RefreshRefusal.allCases)
    func aRefusedRefreshTokenIsNeverSentAgain(_ refusal: RefreshRefusal) async throws {
        try await CapabilityScenario.run(configuration: Self.configuration) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let listener = app.listener
            try await listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            _ = try await listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/login$"), .rewrite([.set(path: "expires_in_ms", value: Self.statedLifetime)]))
            _ = try await listener.addRule(.exactPath(Self.refreshPath), .replace(refusal.answer, forward: .never))
            let signInStarted = app.time.continuous.now.offset
            let session = try await app.signIn(alice)
            let key = session.surface.account.key
            let registry = try #require(app.composition.process?.environment.registry)
            let login = try #require(try await listener.log().compactMap(\.accessToken).first)
            let loginExpires = signInStarted + Self.lifetime
            try await listener.expireAccessToken(login, after: loginExpires - app.time.continuous.now.offset, logout: .soft)
            let mark = try await listener.logMark()

            // Act
            let firstRefresh = try await Self.advanceUntilRefreshAnswered(scenario.server, listener, clock: app.time, since: mark, before: loginExpires)
            let whileUsable = try await registry.account(key)
            try await scenario.server.timeline.advance(by: max(.zero, loginExpires + Self.afterExpiry - app.time.continuous.now.offset))
            let entries = try await listener.finishedLog(since: mark, where: { $0.path == Self.refreshPath || $0.path.hasSuffix("/whoami") || $0.status == 401 })
            let row = try await registry.account(key)

            // Assert
            let refreshes = entries.filter { $0.path == Self.refreshPath }
            let checks = entries.filter { $0.path.hasSuffix("/whoami") && $0.status == 200 }
            #expect(firstRefresh.map { $0 - signInStarted >= Self.lifetime / 2 - .seconds(1) } ?? false, "no refresh at half-life")
            #expect(refreshes.count == 1, "\(refreshes.count) refresh requests; after a refused one there must be none")
            #expect(checks.count <= 1)
            guard case .found(let usable) = whileUsable, case .found(let ended) = row else {
                Issue.record("the account is no longer registered")
                return
            }
            #expect(usable.stage == .active)
            #expect(Self.softLoggedOut(ended.stage), "\(ended.stage)")
        }
    }

    /// The app sees its refresh refused (401 with `soft_logout`, or 403), quits, and the agent takes the account over:
    /// the agent reads the stored pair, which no longer holds a refresh token, so it sends no refresh request either;
    /// it goes on with the access token, and once the listener expired it the session ends softly.
    @Test(arguments: RefreshRefusal.allCases)
    func aRefreshTokenTheAppSawRefusedIsNeverSentByTheAgent(_ refusal: RefreshRefusal) async throws {
        try await CapabilityScenario.run(configuration: Self.configuration) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, agent) = try await scenario.launchAppWithAgent()
            let listener = app.listener
            try await listener.setServerTime(age: .asServed, date: .fromVirtualClock)
            _ = try await listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/login$"), .rewrite([.set(path: "expires_in_ms", value: Self.statedLifetime)]))
            _ = try await listener.addRule(.exactPath(Self.refreshPath), .replace(refusal.answer, forward: .never))
            let signInStarted = app.time.continuous.now.offset
            let session = try await app.signIn(alice)
            let key = session.surface.account.key
            let registry = try #require(app.composition.process?.environment.registry)
            let login = try #require(try await listener.log().compactMap(\.accessToken).first)
            let loginExpires = signInStarted + Self.lifetime
            try await listener.expireAccessToken(login, after: loginExpires - app.time.continuous.now.offset, logout: .soft)
            let mark = try await listener.logMark()
            _ = try await Self.advanceUntilRefreshAnswered(scenario.server, listener, clock: app.time, since: mark, before: loginExpires)
            let refusedRefreshes = try await listener.finishedLog(since: mark, where: { $0.path == Self.refreshPath }).count

            // Act
            let quitMark = try await listener.logMark()
            try await app.quit()
            let alone = try await agent.alone(after: app)
            try await scenario.server.timeline.advance(by: max(.zero, loginExpires + Self.afterExpiry - agent.time.continuous.now.offset))
            try await alone.settle("the agent at rest after the expiry") { true }
            let agentEntries = try await listener.finishedLog(since: quitMark, where: { $0.path == Self.refreshPath || $0.accessToken != nil })
            let row = try await registry.account(key)

            // Assert
            #expect(refusedRefreshes == 1)
            #expect(agentEntries.contains { $0.accessToken == login }, "the agent never used the access token")
            #expect(agentEntries.filter { $0.path == Self.refreshPath }.count == 0)
            guard case .found(let ended) = row else {
                Issue.record("the account is no longer registered")
                return
            }
            #expect(Self.softLoggedOut(ended.stage), "\(ended.stage)")
        }
    }

    /// A server that refuses every fresh token while the `Date` is absent: the login's token expires at once, and the
    /// refresh answers a pair the server never issued, so the server refuses the new token too. At the first refused
    /// request the app refreshes once, resends once with the new token, and when that is refused the session ends softly
    /// and the window says so ("Your session ended"). No further refresh comes, and no sync goes out in the 20 s after.
    @Test func aServerThatRefusesEveryFreshTokenEndsTheSessionSoftlyAndSaysSo() async throws {
        try await CapabilityScenario.run(configuration: Self.configuration) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let listener = app.listener
            try await listener.setProfiles([.noDate])
            _ = try await listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/login$"), .rewrite([.set(path: "expires_in_ms", value: Self.statedLifetime)]))
            let session = try await app.signIn(alice)
            let key = session.surface.account.key
            let registry = try #require(app.composition.process?.environment.registry)
            let login = try #require(try await listener.log().compactMap(\.accessToken).first)
            let unknownPair: JSONValue = ["access_token": "never-issued", "refresh_token": "never-issued-either", "expires_in_ms": 40_000]
            _ = try await listener.addRule(.exactPath(Self.refreshPath), .replace(ReplacementResponse(status: 200, body: .json(unknownPair)), forward: .never))
            let mark = try await listener.logMark()
            try await listener.expireAccessToken(login, logout: .soft)

            // Act
            var firstRefusal: Int?
            for _ in 0..<8 where firstRefusal == nil {
                try await scenario.server.timeline.advance(by: .seconds(5))
                firstRefusal = try await listener.log(since: mark).first { $0.status == 401 }?.index
            }
            let refused = try #require(firstRefusal, "no request was refused within 40 s")
            try await scenario.server.timeline.advance(by: .seconds(5))
            let quiet = try await listener.logMark()
            try await scenario.server.timeline.advance(by: .seconds(20))
            let refreshes = try await listener.finishedLog(since: refused, where: { $0.path == Self.refreshPath })
            let syncs = try await listener.log(since: quiet).filter { $0.path.hasSuffix("/sync") }.count
            let row = try await registry.account(key)
            let banner = String(describing: app.composition.window?.session?.health.selection)

            // Assert
            #expect(refreshes.map(\.status) == [200])
            #expect(syncs == 0)
            guard case .found(let account) = row else {
                Issue.record("the account is no longer registered")
                return
            }
            #expect(Self.softLoggedOut(account.stage), "\(account.stage)")
            #expect(banner.contains("softLoggedOut") || banner.contains("sessionEnded"), "the window shows \(banner)")
        }
    }

    /// Whether `stage` is soft logged out, for any cause.
    static func softLoggedOut(_ stage: AccountStage) -> Bool {
        if case .softLoggedOut = stage {
            return true
        }
        return false
    }

    /// Moves the time line a second at a time until the listener has answered a `POST /refresh` after `mark`, or until one
    /// second before `deadline`; returns `clock`'s reading before the step it came in, nil when none came.
    static func advanceUntilRefreshAnswered(
        _ server: CapabilityServer, _ listener: FaultProxy, clock: ManualTimeSource, since mark: Int, before deadline: Duration
    ) async throws -> Duration? {
        while clock.continuous.now.offset + .seconds(1) < deadline {
            let before = clock.continuous.now.offset
            try await server.timeline.advance(by: .seconds(1))
            if try await listener.finishedLog(since: mark, where: { $0.path == refreshPath }).contains(where: { $0.status != nil }) {
                return before
            }
        }
        return nil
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
    /// Once, from the listener's virtual clock.
    case single
    /// Twice, joined by a comma: an intermediary's before the server's.
    case repeated
    /// Not at all.
    case absent

    /// The listener's profiles for it.
    var profiles: [ProxyProfile] {
        switch self {
        case .single: []
        case .repeated: [.repeatedDate]
        case .absent: [.noDate]
        }
    }

    /// The case name, so a failing case says which it was.
    var testDescription: String { rawValue }
}

/// How a server refuses a refresh token.
enum RefreshRefusal: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// tuwunel: 401 `M_UNKNOWN_TOKEN` with `soft_logout: true`.
    case unknownTokenSoft
    /// Synapse: 403 `M_FORBIDDEN` without `soft_logout`.
    case forbidden

    /// The listener's answer to the refresh.
    var answer: ReplacementResponse {
        switch self {
        case .unknownTokenSoft:
            ReplacementResponse(status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "refresh token expired", "soft_logout": true]))
        case .forbidden:
            ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "refresh token expired"]))
        }
    }

    /// The case name, so a failing case says which it was.
    var testDescription: String { rawValue }
}
