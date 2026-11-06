import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Discovery and OAuth sign-in against tuwunel (EI 1.9, ES 1.4.3; auth report A6, A9). L1: tuwunel's discovery
/// documents and native OIDC server answer, its native login pages are driven by the headless browser, and
/// every request of Fabric goes through the fault proxy.
@Suite
struct SignInIntegrationTests {
    /// The local clock is never consulted: the answers' `Date` comes from the listener's virtual clock, which nobody
    /// moves, and between two sign-ins it jumps two hours ahead, so the second session's tokens are issued exactly
    /// 7,200 s after the first's although no time passed on the Mac, they work, and their schedule sits on the server's
    /// clock (half the 7-day lifetime after the shifted `Date`). A callback of an earlier attempt that arrives again is ignored: no second code exchange, and the
    /// new attempt exchanges only its own code, so two sign-ins make exactly two exchanges and two devices. Each
    /// sign-in is its own authorisation flow and registers a new client at tuwunel (the second sign-in's
    /// registration request reaches the server), and each session keeps the `client_id` it was given; tuwunel may
    /// answer identical client metadata with the same `client_id`, so the two are not compared.
    @Test func oauthLoginWithClockSkewAndDuplicateCallback() async throws {
        try await LoginEnvironment.with(
            configuration: ServerConfiguration(listening: .reserved, oauth: .native), use: .nativeOAuthSignIn, proxyClock: .virtual
        ) { env in
            // Arrange
            try await env.proxy.setServerTime(age: .asServed, date: .fromVirtualClock)
            let metadata = try await env.oauthMetadata()
            let first = try await env.flows.signInWithOAuth(metadata: metadata, on: env.homeserver)
            let earlierCallback = try #require(await env.browser.produced.first)
            await env.browser.queue(earlierCallback)
            try await env.proxy.setProfiles([.skewedAge(age: .zero, timestamp: .zero, date: .seconds(7_200))])
            let mark = try await env.proxy.log().count

            // Act
            let second = try await env.flows.signInWithOAuth(metadata: metadata, on: env.homeserver)
            let exchanges = try await env.proxy.finishedLog(since: mark) { $0.method == "POST" && $0.path.hasPrefix("/_tuwunel/oidc/token") }
            let registrationPath = try #require(metadata.registrationEndpoint.flatMap { URL(string: $0.text)?.path() })
            let registrations = try await env.proxy.log(since: mark).filter { $0.method == "POST" && $0.path == registrationPath }
            let firstOwner = try await env.rawWhoami(first.tokens.access)
            let secondOwner = try await env.rawWhoami(second.tokens.access)

            // Assert
            #expect(exchanges.count == 1)
            #expect(exchanges.allSatisfy { $0.status == 200 })
            #expect(registrations.count == 1)
            #expect(Self.clientId(of: first) != nil)
            #expect(Self.clientId(of: second) != nil)
            #expect(await env.browser.presented.count == 3)
            #expect(await env.browser.produced.count == 2)
            #expect(first.deviceId != second.deviceId)
            #expect(firstOwner == DeviceOwner(user: env.alice.userID.rawValue, device: first.deviceId.rawValue))
            #expect(secondOwner == DeviceOwner(user: env.alice.userID.rawValue, device: second.deviceId.rawValue))
            #expect(second.userId == env.alice.userID)
            guard case .known(let firstIssued) = first.tokens.issuedAt, case .known(let issued) = second.tokens.issuedAt,
                case .scheduled(let schedule) = TokenSchedule(lifetime: second.tokens.lifetime, issuedAt: second.tokens.issuedAt)
            else {
                Issue.record("a session has no issue instant or no schedule: \(first.tokens), \(second.tokens)")
                return
            }
            #expect(firstIssued.duration(to: issued) == .seconds(7_200))
            #expect(issued.duration(to: schedule.dueAt) == .seconds(302_400))
            #expect(issued.duration(to: schedule.expiresAt) == .seconds(604_800))
        }
    }

    /// Discovery from a server name follows `.well-known` to the base URL it names when the server publishes
    /// one, falls back to `https://<server>` when it answers 404, survives a `/versions` held at the listener until 1 ms
    /// before its own first-byte deadline (the clocks move by the discovery profile's bound, and the request's deadline
    /// watch is still waiting then), and ends `.failed(.cancelled)` when the user cancels while `/versions` never
    /// answers. Only the server and the base URL it declares are contacted.
    @Test func discoveryWithAndWithoutWellKnownAndSlowVersions() async throws {
        // Arrange
        let name = try ServerName("fabric.test")
        let published = ServerConfiguration(listening: .reserved, oauth: .native)
        let unpublished = ServerConfiguration.standard

        // Act
        let followed = try await LoginEnvironment.with(configuration: published) { env in
            DiscoveryRun(
                outcome: await env.flows.discover(.serverName(name)), paths: try await env.proxy.log().map(\.path),
                server: try HomeserverURL(validating: env.server.serverURL.absoluteString))
        }
        let fallback = try await LoginEnvironment.with(configuration: unpublished, proxyClock: .virtual) { env in
            _ = try await env.proxy.addRule(.exactPath("/_matrix/client/versions"), .hold(name: "versions", until: .release), times: 1)
            let discovering = env.clocks.activity.root("test.discover") { await env.flows.discover(.serverName(name)) }
            try await env.proxy.awaitPending(.holdsNamed("versions"), .exactly(1))
            await env.clocks.settle()
            await env.clocks.advance(by: GetVersions().timeout.firstByteDeadline - .milliseconds(1))
            let watchedAtLastMillisecond = env.clocks.sleepers.map(\.label).contains("net.exchange.deadlines")
            try await env.proxy.release(name: "versions")
            let slow = await discovering.value
            let wellKnownStatuses = try await env.proxy.finishedLog { $0.path == "/.well-known/matrix/client" }.map(\.status)
            _ = try await env.proxy.addRule(.exactPath("/_matrix/client/versions"), .blackHole, times: 1)
            let cancelled = await withTaskGroup(of: DiscoveryOutcome?.self) { group -> DiscoveryOutcome? in
                group.addTask { await env.flows.discover(.serverName(name)) }
                _ = try? await env.proxy.awaitPending(.blackHoles, .exactly(1))
                group.cancelAll()
                return await group.next() ?? nil
            }
            return FallbackRun(
                slow: slow, watchedAtLastMillisecond: watchedAtLastMillisecond, cancelled: cancelled, wellKnownStatuses: wellKnownStatuses)
        }

        // Assert
        guard case .ready(let followedProfile) = followed.outcome, case .oauth = followedProfile.auth else {
            Issue.record("expected an OAuth profile, got \(followed.outcome)")
            return
        }
        #expect(followedProfile.baseURL == followed.server)
        #expect(followed.paths.first == "/.well-known/matrix/client")
        #expect(followed.paths.contains("/_matrix/client/versions"))
        guard case .ready(let fallbackProfile) = fallback.slow, case .legacy(let flows) = fallbackProfile.auth else {
            Issue.record("expected a legacy profile, got \(fallback.slow)")
            return
        }
        #expect(fallbackProfile.baseURL == (try HomeserverURL(validating: "https://fabric.test")))
        #expect(flows.flows.contains { $0.type == .password })
        #expect(fallback.watchedAtLastMillisecond)
        #expect(fallback.cancelled == .failed(.cancelled))
        #expect(fallback.wellKnownStatuses.count == 1)
        #expect(fallback.wellKnownStatuses.allSatisfy { $0 == 404 })
    }

    /// The `client_id` an OAuth session keeps; `nil` for a legacy one.
    private static func clientId(of session: SignedInSession) -> String? {
        guard case .oauth(let oauth) = session.api else {
            return nil
        }
        return oauth.clientId
    }
}

extension SignInIntegrationTests {
    /// Legacy registration runs tuwunel's UIA through the engine: a wrong registration token is asked for again
    /// with the server's rejection attached, the right one completes the flow, and the new account signs in with
    /// the refresh token it asked for (owner decision 11).
    @Test func registrationReasksAWrongTokenThenSignsIn() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            let token = env.registrationToken()
            let responder = ScriptedUIAResponder(answers: [.registrationToken("not-the-token"), .registrationToken(token)])

            // Act
            let session = try await env.flows.register(
                username: "carol\(UUID().uuidString.prefix(8).lowercased())", password: try StrongPassword("Carol-secret-1"),
                on: ValidationHosts(homeserver: env.homeserver, identityServer: nil, issuer: nil), responder: responder)
            let owner = try await env.rawWhoami(session.tokens.access)

            // Assert
            let asked = responder.asked
            #expect(asked.count == 2)
            #expect(asked.allSatisfy { $0.step == .collectRegistrationToken })
            #expect(asked.first?.previousAttempt == StageError.none)
            #expect(asked.last?.previousAttempt != StageError.none)
            #expect(session.tokens.refresh != .notIssued)
            #expect(owner == DeviceOwner(user: session.userId.rawValue, device: session.deviceId.rawValue))
        }
    }
}

extension SignInIntegrationTests {
    /// The registration-token validity check asks tuwunel's `GET /register/m.login.registration_token/validity`:
    /// the instance's configured token is valid, an unknown one is not, and both answers come from the server.
    @Test func registrationTokenValidityAcceptsTheConfiguredTokenOnly() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            let token = env.registrationToken()
            let mark = try await env.proxy.log().count

            // Act
            let configured = try await env.flows.registrationTokenIsValid(token, on: env.homeserver)
            let unknown = try await env.flows.registrationTokenIsValid("not-the-token", on: env.homeserver)
            let checks = try await env.proxy.finishedLog(since: mark) {
                $0.method == "GET" && $0.path == "/_matrix/client/v1/register/m.login.registration_token/validity"
            }

            // Assert
            #expect(configured == true)
            #expect(unknown == false)
            #expect(checks.map(\.status) == [200, 200])
        }
    }

    /// "Sign in another device": `POST /login/get_token` completes tuwunel's UIA with the account password, and
    /// the token it returns signs a new device in through `m.login.token` exactly once; the same token a second
    /// time is refused as wrong credentials. Its lifetime is the one the server granted (`login_token_ttl`).
    @Test func generatedLoginTokenSignsInAnotherDeviceExactlyOnce() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            let localpart = String(env.alice.userID.rawValue.dropFirst().prefix { $0 != ":" })
            let responder = ScriptedUIAResponder(answers: [.password(Passphrase(env.alice.password))])

            // Act
            let generated = try await env.flows.generateLoginToken(
                for: env.account, on: env.homeserver, user: .user(localpart), responder: responder)
            let session = try await env.flows.signIn(loginToken: generated.loginToken, on: env.homeserver)
            let owner = try await env.rawWhoami(session.tokens.access)
            let replay: SignInFailure?
            do throws(SignInFailure) {
                _ = try await env.flows.signIn(loginToken: generated.loginToken, on: env.homeserver)
                replay = nil
            } catch {
                replay = error
            }

            // Assert
            #expect(responder.asked.map(\.step) == [.collectPassword(.user(localpart))])
            #expect(generated.expiresInMs > 0)
            #expect(generated.expiresInMs == TuwunelConfiguration.loginTokenLifetimeMs)
            #expect(session.userId == env.alice.userID)
            #expect(session.deviceId != env.alice.deviceID)
            #expect(owner == DeviceOwner(user: env.alice.userID.rawValue, device: session.deviceId.rawValue))
            #expect(replay == .wrongCredentials)
        }
    }

    /// On a server that registers guests, guest sign-in gets a guest user and device whose token tuwunel accepts, with
    /// no refresh token (`guest_access.md`).
    @Test func guestSignInBehavesAgainstTuwunel() async throws {
        try await LoginEnvironment.with(configuration: ServerConfiguration(guests: .allowed)) { env in
            // Arrange
            let deviceName = "Fabric guest test"

            // Act
            let session = try await env.flows.signInAsGuest(on: env.homeserver, deviceName: deviceName)
            let owner = try await env.rawWhoami(session.tokens.access)

            // Assert
            #expect(session.userId.rawValue.hasSuffix(":\(env.server.serverName)"))
            #expect(session.userId != env.alice.userID)
            #expect(session.tokens.refresh == .notIssued)
            #expect(owner == DeviceOwner(user: session.userId.rawValue, device: session.deviceId.rawValue))
        }
    }

    /// tuwunel's default refuses guests with `M_GUEST_ACCESS_FORBIDDEN`, and guest sign-in ends as "not offered" with
    /// no session.
    @Test func guestSignInIsNotOfferedWithoutGuestRegistration() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            let flows = env.flows

            // Act
            let refused = await Self.failure { () async throws(SignInFailure) in _ = try await flows.signInAsGuest(on: env.homeserver) }

            // Assert
            #expect(refused == .methodNotOffered)
        }
    }

    /// The failure `operation` ends with, `nil` when it succeeds.
    private static func failure(_ operation: () async throws(SignInFailure) -> Void) async -> SignInFailure? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }
}

/// A UIA responder that answers from a list and records what it was asked.
final class ScriptedUIAResponder: UIAResponder {
    /// The answers left and the requests seen.
    private let state: Mutex<ScriptedUIAState>

    /// A responder answering `answers` in order, then `.cancel`.
    init(answers: [UIAAnswer]) {
        state = Mutex(ScriptedUIAState(answers: answers))
    }

    /// The requests seen.
    var asked: [UIAStageRequest] {
        state.withLock { $0.asked }
    }

    /// Records `request` and gives the next answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        state.withLock { state in
            state.asked.append(request)
            return state.answers.isEmpty ? .cancel : state.answers.removeFirst()
        }
    }
}

/// What a scripted responder holds.
private struct ScriptedUIAState {
    /// The answers left.
    var answers: [UIAAnswer]
    /// The requests seen.
    var asked: [UIAStageRequest] = []
}

/// What discovery against a server publishing `.well-known` gave.
private struct DiscoveryRun: Sendable {
    /// The outcome.
    let outcome: DiscoveryOutcome
    /// The paths the proxy saw, in order.
    let paths: [String]
    /// The server's own base URL, which `.well-known` names.
    let server: HomeserverURL
}

/// What discovery against a server without `.well-known` gave.
private struct FallbackRun: Sendable {
    /// The outcome with a `/versions` answered 1 ms before its first-byte deadline.
    let slow: DiscoveryOutcome
    /// Whether the held `/versions` still had its deadline watch asleep 1 ms before the deadline.
    let watchedAtLastMillisecond: Bool
    /// The outcome of a discovery cancelled while `/versions` never answered.
    let cancelled: DiscoveryOutcome?
    /// The statuses of every `.well-known` request.
    let wellKnownStatuses: [Int?]
}

/// A user on a device, as `whoami` names them.
struct DeviceOwner: Sendable, Equatable {
    /// The user ID.
    let user: String
    /// The device ID.
    let device: String?
}

/// A tenant of the test process's shared tuwunel (`ScenarioServer`) behind the environment's proxy listener, a
/// registered user, and the sign-in executor over the real
/// coordinator whose every request (OAuth endpoints and `https://fabric.test` included) is routed through the
/// proxy. The coordinator's account is the user's, so account-scoped requests (`POST /login/get_token`) carry the
/// user's token. One test clock (`clocks`) drives the coordinator, the sign-in executor and its homeserver-clock
/// estimate, so no deadline passes unless the test moves it.
struct LoginEnvironment: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy.
    let proxy: FaultProxy
    /// The user.
    let alice: TestAccount
    /// The homeserver as Fabric knows it: the proxy.
    let homeserver: HomeserverURL
    /// The coordinator's account, signed in as `alice`.
    let account: AccountKey
    /// The coordinator.
    let coordinator: RequestCoordinator
    /// The browser.
    let browser: TestBrowser
    /// The executor under test.
    let flows: SignInFlows
    /// What the coordinator put on the wire.
    let sent: SentRequests
    /// The clocks of the coordinator, the executor and its estimate.
    let clocks: TestTimeSource

    /// Runs `body` against an environment on a server of `configuration` whose browser signs in as `browserUser`; `use`
    /// says whether the server may be a shared one (a test whose browser signs in on tuwunel's OAuth pages needs its own),
    /// and `proxyClock` which clock the listener's delays, long polls and virtual `Date` wait on.
    static func with<Result: Sendable>(
        configuration: ServerConfiguration = .standard, use: ServerUse = .tenant, signingInAs browserUser: BrowserUser = .environmentUser,
        proxyClock: ProxyClock = .real, body: @Sendable (LoginEnvironment) async throws -> Result
    ) async throws -> Result {
        try await ScenarioServer.with(configuration, proxyClock: proxyClock, use: use) { server, proxy in
            try await body(try await make(server: server, proxy: proxy, browserUser: browserUser))
        }
    }

    /// The authorisation server metadata discovery finds at the proxy.
    func oauthMetadata() async throws -> AuthServerMetadata {
        guard case .ready(let profile) = await flows.discover(.url(homeserver)), case .oauth(let metadata, _) = profile.auth else {
            throw LoginEnvironmentError.noOAuth
        }
        return metadata
    }

    /// The registration token the server was configured with.
    func registrationToken() -> String {
        server.registrationToken
    }

    /// The ID of the first identity provider the server's `m.login.sso` flow lists, found by discovery.
    func ssoProviderID() async throws -> String {
        guard case .ready(let profile) = await flows.discover(.url(homeserver)), case .legacy(let login) = profile.auth,
            let provider = login.flows.first(where: { $0.type == .sso })?.identityProviders?.first
        else {
            throw LoginEnvironmentError.noSSOProvider
        }
        return provider.id
    }

    /// Who `token` belongs to, asked of the server directly.
    func rawWhoami(_ token: AccessToken) async throws -> DeviceOwner {
        let response = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: token.revealForAuthorizationHeader()
        ).requiring(status: 200..<300, path: "whoami")
        let root = try response.document().root
        return DeviceOwner(user: try root.decode(String.self, at: "user_id"), device: try? root.decode(String.self, at: "device_id"))
    }

    /// The environment around a started server and proxy.
    private static func make(server: ScenarioServer, proxy: FaultProxy, browserUser: BrowserUser) async throws -> LoginEnvironment {
        let alice = try await server.registerUser(prefix: "alice")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let account = try AccountKey("b43b43b43b43b43b43b43b43b43b43b4")
        let transport = RoutingTransport(routes: [server.serverURL: proxy.url, try #require(URL(string: "https://fabric.test")): proxy.url])
        let clocks = TestTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver),
                credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: transport,
                time: clocks.timeSource, spill: .memoryOnly))
        let signer: TestAccount =
            switch browserUser {
            case .environmentUser: alice
            case .upstream(let user): user
            }
        let localpart = String(signer.userID.rawValue.dropFirst().prefix { $0 != ":" })
        let browser = await TestBrowser(username: localpart, password: signer.password)
        let flows = SignInFlows(
            sender: coordinator, authenticator: browser, channel: .release, estimate: ServerClockEstimate(time: clocks.timeSource),
            time: clocks.timeSource)
        return LoginEnvironment(
            server: server, proxy: proxy, alice: alice, homeserver: homeserver, account: account, coordinator: coordinator,
            browser: browser, flows: flows, sent: transport.sent, clocks: clocks)
    }
}

/// Whose credentials the environment's browser enters on the login page it is shown.
enum BrowserUser: Sendable {
    /// The environment's own user, on its own server's native OAuth pages.
    case environmentUser
    /// A user of the upstream instance a legacy SSO server brokers to.
    case upstream(TestAccount)
}

/// A login environment that did not reach its starting state.
enum LoginEnvironmentError: Error {
    /// Discovery found no OAuth server.
    case noOAuth
    /// Discovery found no `m.login.sso` flow with a provider.
    case noSSOProvider
}
