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

/// The requests that finish a browser sign-in, failed at the server's door (audit once-and-order-2, G1-1; lead's order
/// sign-in-finish-is-single-use): the person signs in with the stand-in for Google in the loopback stand-in browser (no
/// real browser), the browser hands back, and the proxy in front of the homeserver answers the first exchange with 502
/// (the server never saw it) or drops the server's answer (the server signed in). An exchange spends a token the server
/// accepts once, so it is never sent again: the attempt ends as an uncertain end, and the person's next attempt names the
/// same device, signs in, and leaves the user exactly one device at the server, with no "already used" refusal. `whoami`,
/// which spends nothing, still goes again after a 502. On tuwunel (legacy single sign-on and OAuth through its OAuth
/// server) and on Synapse (legacy single sign-on through its OpenID Connect support).
@Suite
struct SignInFinishRetryIntegrationTests {
    /// What fails the first exchange.
    enum FirstExchange: CaseIterable, CustomTestStringConvertible {
        /// The proxy answers 502 and the server never sees it.
        case badGatewayAtTheProxy
        /// The server answers and the proxy drops the answer: the server signed in.
        case answerDroppedAfterTheServerSignedIn

        var testDescription: String {
            switch self {
            case .badGatewayAtTheProxy: "502 at the proxy"
            case .answerDroppedAfterTheServerSignedIn: "the server's answer dropped"
            }
        }

        /// The proxy's action for the first exchange.
        var action: ProxyFault {
            switch self {
            case .badGatewayAtTheProxy: .replace(SignInFinishRetryIntegrationTests.badGateway, forward: .never)
            case .answerDroppedAfterTheServerSignedIn: .dropAfterForward
            }
        }
    }

    /// tuwunel: the single sign-on's first `POST /login`, then OAuth's first code exchange, fail as `first` says, and each
    /// attempt ends as an uncertain end with its exchange sent once. The next attempt of each names the same device,
    /// signs in (OAuth's `whoami` answered 502 once and asked again after 2 s), and the server lists exactly that one
    /// device for the user; nothing was revoked.
    @Test(arguments: FirstExchange.allCases)
    func singleSignOnAndOAuthOnTuwunelEndUncertainAndTheNextAttemptReplacesTheSession(first: FirstExchange) async throws {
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
            let ssoDevices = HeldSignInDevices()
            let oauthDevices = HeldSignInDevices()
            let mark = try await env.proxy.logMark()
            _ = try await env.proxy.addRule(.exactPath(Self.loginPath, method: .post), first.action, times: 1)
            _ = try await env.proxy.addRule(ProxyMatch(method: .post, path: "^/_tuwunel/oidc/token$"), first.action, times: 1)
            let pauses = ManualTimeSource()

            // Act
            let ssoUncertain = await Self.failing(pauses, pauses: []) { () async throws(SignInFailure) in
                _ = try await Self.flows(env.coordinator, pauses, continuingAs: ada.subject, devices: ssoDevices)
                    .signInWithSSO(on: env.homeserver, provider: .identityProvider(StandInProvider.google.clientID))
            }
            let ssoKept = ssoDevices.device(on: env.homeserver)
            let sso = try await Self.finishing(pauses, pauses: []) {
                try await Self.flows(env.coordinator, pauses, continuingAs: ada.subject, devices: ssoDevices)
                    .signInWithSSO(on: env.homeserver, provider: .identityProvider(StandInProvider.google.clientID))
            }
            let oauthUncertain = await Self.failing(pauses, pauses: []) { () async throws(OAuthFailure) in
                _ = try await Self.flows(env.coordinator, pauses, continuingAs: grace.subject, devices: oauthDevices)
                    .signInWithOAuth(metadata: metadata, on: env.homeserver)
            }
            let oauthKept = oauthDevices.device(on: env.homeserver)
            _ = try await env.proxy.addRule(.exactPath(Self.whoamiPath, method: .get), .replace(Self.badGateway, forward: .after), times: 1)
            let oauth = try await Self.finishing(pauses, pauses: [.seconds(2)]) {
                try await Self.flows(env.coordinator, pauses, continuingAs: grace.subject, devices: oauthDevices)
                    .signInWithOAuth(metadata: metadata, on: env.homeserver)
            }
            let log = try await env.proxy.log(since: mark)
            let ssoListed = try await Self.devices(of: sso.tokens.access, at: env.server.serverURL)
            let oauthListed = try await Self.devices(of: oauth.tokens.access, at: env.server.serverURL)
            let ssoOwner = try await env.rawWhoami(sso.tokens.access)

            // Assert
            #expect(ssoUncertain == .finishUncertain)
            #expect(oauthUncertain == .finishUncertain)
            #expect(log.filter { $0.method == "POST" && $0.path == Self.loginPath }.count == 2)
            #expect(log.filter { $0.method == "POST" && $0.path == "/_tuwunel/oidc/token" }.count == 2)
            #expect(log.filter { $0.path.contains("revoke") || $0.path.hasSuffix("/logout") }.isEmpty)
            #expect(sso.deviceId == ssoKept)
            #expect(oauth.deviceId == oauthKept)
            #expect(ssoListed == [sso.deviceId.rawValue])
            #expect(oauthListed == [oauth.deviceId.rawValue])
            #expect(ssoOwner == DeviceOwner(user: ada.userID(on: server), device: sso.deviceId.rawValue))
            #expect(oauth.userId.rawValue == grace.userID(on: server))
            #expect(ssoDevices.device(on: env.homeserver) == nil)
            #expect(oauthDevices.device(on: env.homeserver) == nil)
        }
    }

    /// Synapse with the stand-in for Google as its OpenID Connect provider: the first `POST /login` fails as `first` says,
    /// and the attempt ends as an uncertain end with its token sent once. The next attempt names the same device and
    /// signs in (Synapse answers 200, never "already used"), and Synapse lists exactly that one device for the user.
    @Test(arguments: FirstExchange.allCases)
    func singleSignOnOnSynapseEndsUncertainAndTheNextAttemptReplacesTheSession(first: FirstExchange) async throws {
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
                let seen = try await Self.synapseScenario(synapse, proxy: proxy, google: google, first: first)
                await proxy.stop()
                return seen
            } catch {
                await proxy.stop()
                throw error
            }
        }

        // Assert
        #expect(seen.uncertain == .finishUncertain)
        #expect(seen.logins.count == 2)
        #expect(seen.logins.last == 200)
        #expect(seen.session.deviceId == seen.kept)
        #expect(seen.listed == [seen.session.deviceId.rawValue])
        #expect(seen.owner == DeviceOwner(user: seen.session.userId.rawValue, device: seen.session.deviceId.rawValue))
        #expect(seen.session.userId.rawValue == seen.expectedUser)
    }

    /// The Synapse scenario behind `proxy`: what the proxy, Synapse and the two attempts showed.
    private static func synapseScenario(
        _ synapse: SynapseInstance, proxy: FaultProxy, google: StandInIdentityProvider, first: FirstExchange
    ) async throws -> SynapseSeen {
        let tag = UUID().uuidString.lowercased().prefix(8)
        let ada = StandInAccount.named("synapse-ada-\(tag)")
        try await google.addAccount(ada, to: .google)
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let clocks = ManualTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: try AccountKey("c54c54c54c54c54c54c54c54c54c54c5"), homeserver: homeserver),
                credentials: StaticToken(token: AccessToken("unused")),
                transport: RoutingTransport(routes: [synapse.baseURL: proxy.url]), time: clocks.timeSource, spill: .memoryOnly))
        let provider = SSOProvider.identityProvider("oidc-google")
        let devices = HeldSignInDevices()
        let mark = try await proxy.logMark()
        _ = try await proxy.addRule(.exactPath(Self.loginPath, method: .post), first.action, times: 1)
        let pauses = ManualTimeSource()
        let uncertain = await Self.failing(pauses, pauses: []) { () async throws(SignInFailure) in
            _ = try await Self.flows(coordinator, pauses, continuingAs: ada.subject, devices: devices).signInWithSSO(on: homeserver, provider: provider)
        }
        let kept = devices.device(on: homeserver)
        let session = try await Self.finishing(pauses, pauses: []) {
            try await Self.flows(coordinator, pauses, continuingAs: ada.subject, devices: devices).signInWithSSO(on: homeserver, provider: provider)
        }
        let logins = try await proxy.log(since: mark).filter { $0.method == "POST" && $0.path == Self.loginPath }
        let owner = try await HarnessHTTP(baseURL: synapse.baseURL).send(
            RawAdminRequest(method: .get, path: Self.whoamiPath), bearer: session.tokens.access.revealForAuthorizationHeader()
        ).requiring(status: 200..<300, path: "whoami").document().root
        return SynapseSeen(
            uncertain: uncertain, kept: kept, logins: logins.map(\.status), session: session,
            listed: try await Self.devices(of: session.tokens.access, at: synapse.baseURL),
            owner: DeviceOwner(user: try owner.decode(String.self, at: "user_id"), device: try? owner.decode(String.self, at: "device_id")),
            expectedUser: ada.userID(on: synapse.serverName))
    }

    // MARK: Helpers

    /// `POST /login`.
    private static let loginPath = "/_matrix/client/v3/login"
    /// `GET /account/whoami`.
    private static let whoamiPath = "/_matrix/client/v3/account/whoami"
    /// A proxy's 502 page.
    static let badGateway = ReplacementResponse(status: 502, body: .text("<html>Bad Gateway</html>"), contentType: "text/html")

    /// The device IDs the server lists for the owner of `token` (`GET /devices`), sorted, asked of the server directly.
    private static func devices(of token: AccessToken, at server: URL) async throws -> [String] {
        let root = try await HarnessHTTP(baseURL: server).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), bearer: token.revealForAuthorizationHeader()
        ).requiring(status: 200..<300, path: "devices").document().root
        return try root.member("devices").elements().map { try $0.decode(String.self, at: "device_id") }.sorted()
    }

    /// Sign-in flows over `coordinator` whose browser sheet is the loopback browser continuing as `account`, keeping the
    /// attempt's device in `devices`, with exact pauses on `clocks`: a manual clock of the executor's own, apart from the
    /// coordinator's, so that the only sleeps on it are the sign-in's pauses.
    @MainActor
    private static func flows(
        _ coordinator: RequestCoordinator, _ clocks: ManualTimeSource, continuingAs account: String, devices: any SignInDeviceMemory
    ) -> SignInFlows {
        SignInFlows(
            sender: coordinator, authenticator: SystemWebAuthenticator(starter: LoopbackBrowser(account: account)), channel: .tests,
            estimate: ServerClockEstimate(time: clocks.timeSource), time: clocks.timeSource, jitter: .none, devices: devices)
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
    /// How the first attempt ended.
    let uncertain: SignInFailure?
    /// The device the memory kept after it.
    let kept: DeviceId?
    /// The statuses of both attempts' `POST /login` requests at the proxy.
    let logins: [Int?]
    /// The second attempt's session.
    let session: SignedInSession
    /// The device IDs Synapse lists for the user afterwards.
    let listed: [String]
    /// Who Synapse's `whoami` says the session's token belongs to.
    let owner: DeviceOwner
    /// The Matrix user the stand-in account maps to on Synapse.
    let expectedUser: String
}
