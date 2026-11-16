import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The requests that finish a browser sign-in, failed at the server's door (audit once-and-order-2, G1-1): the person
/// signs in with the stand-in for Google in the loopback stand-in browser (no real browser), the browser hands back, and
/// the proxy in front of the homeserver answers the first finishing request with 502 or drops its answer. The sign-in
/// must go on to a session the server itself confirms, after the app's own pause on the executor's clock, without a
/// second trip through the browser; a server that keeps failing ends it after a few tries; and a token the server
/// already used is refused for good and never sent a third time. On tuwunel (legacy single sign-on and OAuth through its
/// OAuth server) and on Synapse (legacy single sign-on through its OpenID Connect support).
@Suite
struct SignInFinishRetryIntegrationTests {
    /// tuwunel: the first `POST /login` of the single sign-on is answered 502 at the proxy (the server never sees it), and
    /// the same token goes again 2 s later and signs in; then OAuth, whose first code exchange is answered 502 and whose
    /// first `whoami` reaches tuwunel but is answered 502 (a dropped answer would not do: the system's URL loading sends a
    /// `GET` again by itself when its connection drops), signs in after 2 s each. tuwunel's `whoami` confirms both
    /// sessions, the browser was opened once per sign-in, and no token was revoked.
    @Test func singleSignOnAndOAuthOnTuwunelFinishAfterTheServerFailsOnce() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered, oauth: .brokered)
        try await LoginEnvironment.with(configuration: configuration) { env in
            // Arrange
            let local = String(env.alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
            let server = String(env.alice.userID.rawValue.drop { $0 != ":" }.dropFirst())
            let ada = StandInAccount.named("finish-sso-\(local)")
            let grace = StandInAccount.named("finish-oauth-\(local)", givenName: "Grace", familyName: "Hopper")
            try await google.addAccount(ada, to: .google)
            try await google.addAccount(grace, to: .google)
            let metadata = try await env.oauthMetadata()
            let mark = try await env.proxy.logMark()
            _ = try await env.proxy.addRule(
                .exactPath(Self.loginPath, method: .post), .replace(Self.badGateway, forward: .never), times: 1)
            _ = try await env.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_tuwunel/oidc/token$"), .replace(Self.badGateway, forward: .never), times: 1)
            _ = try await env.proxy.addRule(.exactPath(Self.whoamiPath, method: .get), .replace(Self.badGateway, forward: .after), times: 1)

            // Act
            let pauses = ManualTimeSource()
            let sso = try await Self.finishing(pauses, pauses: [.seconds(2)]) {
                try await Self.flows(env.coordinator, pauses, continuingAs: ada.subject)
                    .signInWithSSO(on: env.homeserver, provider: .identityProvider(StandInProvider.google.clientID))
            }
            let oauth = try await Self.finishing(pauses, pauses: [.seconds(2), .seconds(2)]) {
                try await Self.flows(env.coordinator, pauses, continuingAs: grace.subject).signInWithOAuth(metadata: metadata, on: env.homeserver)
            }
            let log = try await env.proxy.log(since: mark)
            let ssoOwner = try await env.rawWhoami(sso.tokens.access)
            let oauthOwner = try await env.rawWhoami(oauth.tokens.access)

            // Assert
            #expect(log.filter { $0.method == "POST" && $0.path == Self.loginPath }.map(\.status) == [502, 200])
            #expect(log.filter { $0.method == "POST" && $0.path == "/_tuwunel/oidc/token" }.map(\.status) == [502, 200])
            #expect(log.filter { $0.method == "GET" && $0.path == Self.whoamiPath }.map(\.status) == [502, 200])
            #expect(log.filter { $0.path.contains("revoke") || $0.path.hasSuffix("/logout") }.isEmpty)
            #expect(sso.userId.rawValue == ada.userID(on: server))
            #expect(ssoOwner == DeviceOwner(user: ada.userID(on: server), device: sso.deviceId.rawValue))
            #expect(oauth.userId.rawValue == grace.userID(on: server))
            #expect(oauthOwner == DeviceOwner(user: grace.userID(on: server), device: oauth.deviceId.rawValue))
        }
    }

    /// tuwunel: every `POST /login` of the single sign-on is answered 502. The token is sent five times, 2, 4, 8 and 16 s
    /// apart on the executor's clock, and the sign-in then ends with the server's failure, which the page shows.
    @Test func singleSignOnOnTuwunelEndsAfterAFewTriesWhenTheServerKeepsFailing() async throws {
        let google = try await StandInIdentityProvider.shared()
        let configuration = try await google.configuration(providers: [.google], password: .notOffered)
        try await LoginEnvironment.with(configuration: configuration) { env in
            // Arrange
            let local = String(env.alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
            let ada = StandInAccount.named("failing-\(local)")
            try await google.addAccount(ada, to: .google)
            let mark = try await env.proxy.logMark()
            _ = try await env.proxy.addRule(.exactPath(Self.loginPath, method: .post), .replace(Self.badGateway, forward: .never))
            let pauses = ManualTimeSource()
            let flows = await Self.flows(env.coordinator, pauses, continuingAs: ada.subject)

            // Act
            let failure = await Self.failing(pauses, pauses: [.seconds(2), .seconds(4), .seconds(8), .seconds(16)]) { () async throws(SignInFailure) in
                _ = try await flows.signInWithSSO(on: env.homeserver, provider: .identityProvider(StandInProvider.google.clientID))
            }
            let logins = try await env.proxy.log(since: mark).filter { $0.method == "POST" && $0.path == Self.loginPath }

            // Assert
            #expect(failure == .network(.serverUnavailable(status: 502)))
            #expect(logins.map(\.status) == Array(repeating: 502, count: 5))
        }
    }

    /// Synapse with the stand-in for Google as its OpenID Connect provider: the first `POST /login` is answered 502 at the
    /// proxy and the same token goes again 2 s later and signs in, which Synapse's `whoami` confirms. Then a second
    /// sign-in whose first `POST /login` Synapse answers but whose answer the proxy drops: the token was used, so the
    /// second try is refused 403 and the sign-in ends at once as refused, with no third try.
    @Test func singleSignOnOnSynapseFinishesAfterAFailureAndStopsAtAUsedToken() async throws {
        // Arrange
        let google = try await StandInIdentityProvider.shared()
        let issuer = try await google.prepare(.google)
        let options = SynapseOptions(
            passwordSignIn: .refused,
            identityProvider: OIDCProvider(issuer: issuer, clientID: StandInProvider.google.clientID, clientSecret: StandInProvider.google.clientSecret))
        let slot = await HarnessPool(capacity: 1, environment: .current).acquire()

        // Act
        let seen = try await SynapseInstance.withInstance(options, using: slot) { synapse in
            let proxy = try await FaultProxy.start(upstream: synapse.baseURL)
            do {
                let seen = try await Self.synapseScenario(synapse, proxy: proxy, google: google)
                await proxy.stop()
                return seen
            } catch {
                await proxy.stop()
                throw error
            }
        }

        // Assert
        #expect(seen.firstLogins == [502, 200])
        #expect(seen.owner == DeviceOwner(user: seen.session.userId.rawValue, device: seen.session.deviceId.rawValue))
        #expect(seen.session.userId.rawValue == seen.expectedUser)
        #expect(seen.refused == .wrongCredentials)
        #expect(seen.secondLogins.count == 2)
        #expect(seen.secondLogins.last == 403)
    }

    /// The Synapse scenario of `singleSignOnOnSynapseFinishesAfterAFailureAndStopsAtAUsedToken`, behind `proxy`: what the
    /// proxy, Synapse and the two sign-ins showed.
    private static func synapseScenario(_ synapse: SynapseInstance, proxy: FaultProxy, google: StandInIdentityProvider) async throws -> SynapseSeen {
        let tag = UUID().uuidString.lowercased().prefix(8)
        let ada = StandInAccount.named("synapse-ada-\(tag)")
        let grace = StandInAccount.named("synapse-grace-\(tag)", givenName: "Grace", familyName: "Hopper")
        try await google.addAccount(ada, to: .google)
        try await google.addAccount(grace, to: .google)
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let clocks = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: try AccountKey("c54c54c54c54c54c54c54c54c54c54c5"), homeserver: homeserver),
                credentials: StaticToken(token: AccessToken("unused")),
                transport: RoutingTransport(routes: [synapse.baseURL: proxy.url]), time: clocks.timeSource, spill: .memoryOnly))
        let provider = SSOProvider.identityProvider("oidc-google")
        let mark = try await proxy.logMark()
        _ = try await proxy.addRule(.exactPath(Self.loginPath, method: .post), .replace(Self.badGateway, forward: .never), times: 1)
        let pauses = ManualTimeSource()
        let session = try await Self.finishing(pauses, pauses: [.seconds(2)]) {
            try await Self.flows(coordinator, pauses, continuingAs: ada.subject).signInWithSSO(on: homeserver, provider: provider)
        }
        let afterFirst = try await proxy.logMark()
        _ = try await proxy.addRule(.exactPath(Self.loginPath, method: .post), .dropAfterForward, times: 1)
        let refused = await Self.failing(pauses, pauses: [.seconds(2)]) { () async throws(SignInFailure) in
            _ = try await Self.flows(coordinator, pauses, continuingAs: grace.subject).signInWithSSO(on: homeserver, provider: provider)
        }
        let first = try await proxy.log(since: mark).filter { $0.method == "POST" && $0.path == Self.loginPath }.prefix(2)
        let second = try await proxy.log(since: afterFirst).filter { $0.method == "POST" && $0.path == Self.loginPath }
        let owner = try await HarnessHTTP(baseURL: synapse.baseURL).send(
            RawAdminRequest(method: .get, path: Self.whoamiPath), bearer: session.tokens.access.revealForAuthorizationHeader()
        ).requiring(status: 200..<300, path: "whoami").document().root
        return SynapseSeen(
            firstLogins: first.map(\.status), secondLogins: second.map(\.status), session: session,
            owner: DeviceOwner(user: try owner.decode(String.self, at: "user_id"), device: try? owner.decode(String.self, at: "device_id")),
            expectedUser: ada.userID(on: synapse.serverName), refused: refused)
    }

    // MARK: Helpers

    /// `POST /login`.
    private static let loginPath = "/_matrix/client/v3/login"
    /// `GET /account/whoami`.
    private static let whoamiPath = "/_matrix/client/v3/account/whoami"
    /// A proxy's 502 page.
    private static let badGateway = ReplacementResponse(status: 502, body: .text("<html>Bad Gateway</html>"), contentType: "text/html")

    /// Sign-in flows over `coordinator` whose browser sheet is the loopback browser continuing as `account`, with exact
    /// pauses on `clocks`: a manual clock of the executor's own, apart from the coordinator's, so that the only sleeps on
    /// it are the sign-in's pauses (the coordinator's request timeouts sleep on its own clock, which never moves).
    @MainActor
    private static func flows(_ coordinator: RequestCoordinator, _ clocks: ManualTimeSource, continuingAs account: String) -> SignInFlows {
        SignInFlows(
            sender: coordinator, authenticator: SystemWebAuthenticator(starter: LoopbackBrowser(account: account)), channel: .tests,
            estimate: ServerClockEstimate(time: clocks.timeSource), time: clocks.timeSource, jitter: .none)
    }

    /// Runs `body` while moving `clocks` through `pauses`, each once the sign-in sleeps; returns its value.
    private static func finishing<Value: Sendable>(
        _ clocks: ManualTimeSource, pauses: [Duration], _ body: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await run(clocks, pauses: pauses) { () async -> Result<Value, any Error> in
            do {
                return .success(try await body())
            } catch {
                return .failure(error)
            }
        }.get()
    }

    /// Runs `body`, which must fail, while moving `clocks` through `pauses`; returns its failure.
    private static func failing<Failure: Error & Sendable>(
        _ clocks: ManualTimeSource, pauses: [Duration], _ body: @escaping @Sendable () async throws(Failure) -> Void
    ) async -> Failure? {
        let result = await run(clocks, pauses: pauses) { () async -> Result<Void, Failure> in
            do throws(Failure) {
                try await body()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        guard case .failure(let failure) = result else {
            return nil
        }
        return failure
    }

    /// Runs `body` while a driver moves `clocks` through `pauses`; the driver is cancelled when `body` ends, and a pause
    /// that is not the one expected cancels `body`, so a sign-in that does not pause as expected ends the test instead of
    /// leaving it waiting.
    private static func run<Value: Sendable>(
        _ clocks: ManualTimeSource, pauses: [Duration], _ body: @escaping @Sendable () async -> Value
    ) async -> Value {
        let work = Task { await body() }
        let driver = Task {
            guard await advance(clocks, through: pauses) else {
                work.cancel()
                return
            }
            if await clocks.continuous.sleepers(atLeast: 1) == .reached {
                Issue.record("the sign-in slept again after the \(pauses.count) pauses expected")
                work.cancel()
            }
        }
        let value = await work.value
        driver.cancel()
        await driver.value
        return value
    }

    /// Waits for the sign-in to sleep before each of `pauses` and moves the clock to its wake-up, which must be exactly
    /// the pause; `false` (recorded as an issue) when the clock's next sleeper waits for anything else, and `false`
    /// without an issue when the driver is cancelled because the sign-in ended.
    private static func advance(_ clocks: ManualTimeSource, through pauses: [Duration]) async -> Bool {
        for pause in pauses {
            guard await clocks.continuous.sleepers(atLeast: 1) == .reached else {
                return false
            }
            let next = clocks.continuous.nextDeadline?.after
            guard next == pause else {
                Issue.record("the sign-in's pause was \(String(describing: next)), not \(pause)")
                return false
            }
            await clocks.advance(by: pause)
        }
        return true
    }
}

/// What the Synapse scenario showed.
private struct SynapseSeen: Sendable {
    /// The statuses of the first sign-in's `POST /login` requests at the proxy.
    let firstLogins: [Int?]
    /// The statuses of the second sign-in's.
    let secondLogins: [Int?]
    /// The first sign-in's session.
    let session: SignedInSession
    /// Who Synapse's `whoami` says the session's token belongs to.
    let owner: DeviceOwner
    /// The Matrix user the stand-in account maps to on Synapse.
    let expectedUser: String
    /// How the second sign-in ended.
    let refused: SignInFailure?
}
