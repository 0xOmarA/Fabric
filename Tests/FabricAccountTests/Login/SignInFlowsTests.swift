import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The sign-in executor over a scripted coordinator and browser (EI 1.9, ES 1.4.3). Weaker oracle: answers are
/// scripted from the specification; the integration suite runs the same flows against tuwunel.
struct SignInFlowsTests {
    /// A password sign-in asks for no refresh token and names no device, and its session carries the server's
    /// device, no refresh token and a schedule on the answer's `Date`.
    @Test func passwordSignInAsksForNoRefreshTokenAndNoDevice() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .login,
            .value(
                LoginResponse(
                    userId: try UserId("@alice:example.org"), accessToken: AccessToken("access-1"), expiresInMs: 60_000,
                    deviceId: try DeviceId("NEWDEVICE")),
                date: .known(ServerInstant(milliseconds: 5_000_000))))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let session = try await flows.signIn(user: .user("alice"), password: Passphrase("secret"), on: Self.homeserver)

        // Assert
        let body = try JSONDocument.parse(try #require(sender.requests(.login).first?.body)).root
        #expect(try body.decode(Bool.self, at: "refresh_token") == false)
        #expect(body["device_id"] == nil)
        #expect(session.deviceId == (try DeviceId("NEWDEVICE")))
        #expect(session.api == .legacy)
        #expect(session.tokens.refresh == .notIssued)
        #expect(
            TokenSchedule(lifetime: session.tokens.lifetime, issuedAt: session.tokens.issuedAt)
                == .scheduled(
                    RefreshSchedule(dueAt: ServerInstant(milliseconds: 5_030_000), expiresAt: ServerInstant(milliseconds: 5_060_000))))
    }

    /// A wrong password is its own typed failure, never a transport error.
    @Test func wrongPasswordIsWrongCredentials() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, .failure(.rejected(.forbidden, status: 403)))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.signIn(user: .user("alice"), password: Passphrase("wrong"), on: Self.homeserver)
        }

        // Assert
        #expect(failure == .wrongCredentials)
    }

    /// Discovery before sign-in reads `/versions` in the anonymous scope of the server the user typed, which the
    /// coordinator never gives a token, although `/versions` sends one in an account's scope (versions.yaml:37-40).
    @Test func discoveryVersionsProbeStaysAnonymous() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.getVersions, .value(SupportedVersions(versions: ["v1.12"])))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        _ = await flows.discover(.url(Self.homeserver))

        // Assert
        #expect(GetVersions.auth == .optionalToken)
        #expect(sender.requests(.getVersions).map(\.scope) == [.anonymous(Self.homeserver)])
    }

    /// The production executor checks the identity server `.well-known` declares with `GET /_matrix/identity/v2` in an
    /// identity server's scope that carries no token (so the request goes to that server and never to the homeserver),
    /// together with `/versions`, and the profile names the server once its status check answered.
    @Test func discoveryProbesTheDeclaredIdentityServer() async throws {
        // Arrange
        let sender = ScriptedSender()
        let base = try HomeserverURL(validating: "https://matrix.example.org")
        let identity = try IdentityServerURL(validating: "https://id.example.org")
        sender.script(
            .getWellknown, .value(ClientWellKnown(homeserverBaseURL: "https://matrix.example.org", identityServerBaseURL: "https://id.example.org")))
        sender.script(.getVersions, .value(SupportedVersions(versions: ["v1.12"])))
        sender.script(.identityPingV2, .value(JSONObject()))
        sender.script(.getAuthMetadata, .failure(.rejected(.unrecognized, status: 404)))
        sender.script(.getLoginFlows, .value(LoginFlows(flows: [LoginFlow(type: .password)])))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let outcome = await flows.discover(.serverName(try ServerName("example.org")))

        // Assert
        let status = try #require(sender.requests(.identityPingV2).first)
        #expect(status.scope == .identityServer(IdentityServerScope(requester: .discovery, server: identity, credential: .anonymous)))
        #expect(status.target == "/_matrix/identity/v2")
        #expect(sender.requests(.identityPingV2).count == 1)
        #expect(sender.requests(.getVersions).map(\.scope) == [.anonymous(base)])
        guard case .ready(let profile) = outcome else {
            Issue.record("discovery did not finish ready: \(outcome)")
            return
        }
        #expect(profile.identityServer == .declared(identity))
    }

    /// A guest sign-in registers with the guest kind under the anonymous scope, naming only the device, and its
    /// session carries the guest the server created and the token, with no refresh token.
    @Test func guestSignInRegistersTheGuestKindUnderTheAnonymousScope() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@guest_1:example.org"), accessToken: AccessToken("guest-token"), deviceId: try DeviceId("GUESTDEVICE"))))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let session = try await flows.signInAsGuest(on: Self.homeserver, deviceName: "Fabric (guest)")

        // Assert
        let request = try #require(sender.requests(.register).first)
        #expect(request.query == [QueryItem(name: "kind", value: "guest")])
        #expect(request.scope == .anonymous(Self.homeserver))
        #expect(request.text == #"{"initial_device_display_name":"Fabric (guest)"}"#)
        #expect(session.userId == (try UserId("@guest_1:example.org")))
        #expect(session.deviceId == (try DeviceId("GUESTDEVICE")))
        #expect(session.tokens.access == AccessToken("guest-token"))
        #expect(session.tokens.refresh == .notIssued)
    }

    /// A server that does not register guests answers `M_GUEST_ACCESS_FORBIDDEN` or `M_FORBIDDEN`, and both end as
    /// "not offered"; another rejection stays the network failure it is.
    @Test func refusedGuestSignInIsNotOffered() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.register, .failure(.rejected(.guestAccessForbidden, status: 403)))
        sender.script(.register, .failure(.rejected(.forbidden, status: 403)))
        sender.script(.register, .failure(.rejected(.invalidParam, status: 400)))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        var failures: [SignInFailure?] = []
        for _ in 0..<3 {
            failures.append(await Self.failure { () async throws(SignInFailure) in _ = try await flows.signInAsGuest(on: Self.homeserver) })
        }

        // Assert
        #expect(failures == [.methodNotOffered, .methodNotOffered, .network(.rejected(.invalidParam, status: 400))])
    }

    /// SSO opens the redirect with the bundle-identifier callback and exchanges the callback's `loginToken` once
    /// as `m.login.token`.
    @Test func ssoExchangesTheCallbackLoginTokenOnce() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .login,
            .value(LoginResponse(userId: try UserId("@alice:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("SSODEVICE"))))
        let browser = await ScriptedBrowser { _, _ in
            .success(.callback(URL(string: "app.fabric.mac:/sso/callback?loginToken=token-1")!))
        }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let session = try await flows.signInWithSSO(on: Self.homeserver, provider: .identityProvider("oidc-1"))

        // Assert
        let presented = await browser.presented
        #expect(presented.count == 1)
        #expect(presented.first?.completion == .callback(scheme: "app.fabric.mac"))
        #expect(presented.first.flatMap { ScriptedBrowser.query("redirectUrl", of: $0.url) } == "app.fabric.mac:/sso/callback")
        #expect(presented.first?.url.path() == "/_matrix/client/v3/login/sso/redirect/oidc-1")
        let body = try JSONDocument.parse(try #require(sender.requests(.login).first?.body)).root
        #expect(try body.decode(String.self, at: "type") == "m.login.token")
        #expect(try body.decode(String.self, at: "token") == "token-1")
        #expect(sender.requests(.login).count == 1)
        #expect(session.deviceId == (try DeviceId("SSODEVICE")))
    }

    /// A callback carrying another attempt's `state` is ignored and the sheet opens again; only the attempt's own
    /// code is exchanged, once, with its PKCE verifier; `whoami` with the new token confirms the device of the
    /// scope (auth report A6).
    @Test func oauthIgnoresAnotherAttemptsCallbackAndExchangesItsOwnCodeOnce() async throws {
        // Arrange
        let sender = ScriptedSender()
        let device = Mutex<String?>(nil)
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(
            .oauthToken,
            .value(
                OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer", expiresIn: 300, refreshToken: RefreshToken("refresh-1")),
                date: .known(ServerInstant(milliseconds: 9_000_000))))
        sender.script(
            .getTokenOwner,
            .computed {
                .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: device.withLock { $0 }.flatMap { try? DeviceId($0) }))
            })
        let browser = await ScriptedBrowser { request, index in
            let state = ScriptedBrowser.query("state", of: request.url) ?? ""
            device.withLock { $0 = ScriptedBrowser.query("scope", of: request.url)?.components(separatedBy: "device:").last }
            let returned = index == 0 ? "stale-state" : state
            return .success(.callback(URL(string: "app.fabric.mac:/oauth/callback?state=\(returned)&code=code-\(index)")!))
        }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let session = try await flows.signInWithOAuth(metadata: try Self.metadata(), on: Self.homeserver)

        // Assert
        let presented = await browser.presented
        let exchanges = sender.requests(.oauthToken).map(\.text)
        #expect(presented.count == 2)
        #expect(exchanges.count == 1)
        #expect(exchanges.first?.contains("grant_type=authorization_code&code=code-1&") == true)
        #expect(exchanges.first?.contains("code_verifier=") == true)
        #expect(session.deviceId.rawValue == device.withLock { $0 })
        #expect(session.deviceId.rawValue.count == 10)
        #expect(session.api == .oauth(OAuthSession(metadata: try Self.metadata(), clientId: "client-1")))
        #expect(session.tokens.refresh == .issued(RefreshToken("refresh-1")))
        guard case .provisional(let credential) = sender.requests(.getTokenOwner).first?.scope else {
            Issue.record("whoami did not carry the new token")
            return
        }
        #expect(credential.token == AccessToken("access-1"))
    }

    /// The device grant shows the user code, polls through `authorization_pending` and `slow_down` (5 s slower
    /// after it) on the continuous clock, and signs in once approved.
    @Test func deviceGrantPollsThroughPendingAndSlowDown() async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(
            .oauthDeviceAuthorization,
            .value(
                DeviceAuthorizationResponse(
                    deviceCode: DeviceCode("device-code-1"), userCode: "BCDFG-HJKLM", verificationURI: "https://auth.example.org/device",
                    expiresIn: 600, interval: 2)))
        sender.script(.oauthToken, .failure(.rejected(.oauth(.authorizationPending), status: 400)))
        sender.script(.oauthToken, .failure(.rejected(.oauth(.slowDown), status: 400)))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(
            .getTokenOwner,
            .computed {
                let form = sender.requests(.oauthDeviceAuthorization).first.flatMap { URLComponents(string: "form:?" + $0.text) }
                let scope = form?.queryItems?.first { $0.name == "scope" }?.value?.components(separatedBy: "device:").last
                return .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: scope.flatMap { try? DeviceId($0) }))
            })
        let presenter = RecordingPresenter()
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }, time: time)
        let metadata = try Self.metadata()

        // Act
        let session = try await withThrowingTaskGroup(of: SignedInSession?.self) { group -> SignedInSession? in
            group.addTask { try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: presenter) }
            for step in [Duration.seconds(2), .seconds(2), .seconds(7)] {
                await time.continuous.sleepers(atLeast: 1)
                await time.advance(by: step)
            }
            return try await group.next() ?? nil
        }

        // Assert
        #expect(presenter.prompts.map(\.userCode) == ["BCDFG-HJKLM"])
        #expect(sender.requests(.oauthToken).count == 3)
        #expect(sender.requests(.oauthToken).allSatisfy { $0.text.contains("device_code=device-code-1") })
        #expect(session?.tokens.access == AccessToken("access-1"))
        #expect(time.continuous.now.offset == .seconds(11))
    }

    /// Legacy registration answers its UIA flow in order (registration token from the user, terms from the user,
    /// dummy at once) and signs in the new device without a refresh token.
    @Test func registrationAnswersTokenTermsAndDummyInOrder() async throws {
        // Arrange
        let sender = ScriptedSender()
        let session = try UIASessionID("uia-1")
        let flow = [UIAFlow(stages: [.registrationToken, .terms, .dummy])]
        sender.script(.register, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flow))))
        sender.script(
            .register, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flow, completed: [.registrationToken]))))
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flow, completed: [.registrationToken, .terms]))))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [.registrationToken("token-1"), .acceptedTerms])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let signedIn = try await flows.register(username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)

        // Assert
        let stages = try sender.requests(.register).map { request -> String? in
            let root = try JSONDocument.parse(try #require(request.body)).root
            return root["auth"].flatMap { try? $0.decode(String.self, at: "type") }
        }
        #expect(stages == [nil, "m.login.registration_token", "m.login.terms", "m.login.dummy"])
        #expect(responder.asked.map(\.step) == [.collectRegistrationToken, .acceptTerms([])])
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
        #expect(signedIn.tokens.refresh == .notIssued)
    }

    /// The executor asks `.well-known` of the hostname of `@ada:example.org:8448` (anonymously, at
    /// `https://example.org`), and a 503 from it ends discovery with the prompt, sending no `/versions`; a 404
    /// instead goes on to `/versions` at the server name with its port. The exact URL on the wire is checked over
    /// the real coordinator by `SignInCompositionTests`.
    @Test func discoveryAsksTheHostnameAndPromptsOnServerErrors() async throws {
        // Arrange
        let failing = ScriptedSender()
        failing.script(.getWellknown, .failure(.serverUnavailable(status: 503)))
        let missing = ScriptedSender()
        missing.script(.getWellknown, .failure(.rejected(.unrecognized, status: 404)))
        missing.script(.getVersions, .failure(.connectivity(.refused)))
        let browser = await ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }
        let user = try UserId("@ada:example.org:8448")

        // Act
        let prompted = await Self.flows(sender: failing, browser: browser).discover(.userId(user))
        let fellBack = await Self.flows(sender: missing, browser: browser).discover(.userId(user))

        // Assert
        #expect(prompted == .prompt(.wellKnownUnavailable(.serverUnavailable(status: 503))))
        #expect(failing.requests(.getWellknown).map(\.scope) == [.anonymous(try HomeserverURL(validating: "https://example.org"))])
        #expect(failing.requests(.getVersions).isEmpty)
        #expect(fellBack == .failed(.versionsUnreachable(.connectivity(.refused))))
        #expect(missing.requests(.getVersions).map(\.scope) == [.anonymous(try HomeserverURL(validating: "https://example.org:8448"))])
    }

    /// The executor under test.
    private static func flows(sender: ScriptedSender, browser: ScriptedBrowser, time: ManualTimeSource = ManualTimeSource()) async -> SignInFlows {
        SignInFlows(
            sender: sender, authenticator: browser, channel: .release, estimate: ServerClockEstimate(time: time.timeSource),
            time: time.timeSource)
    }

    /// The homeserver of the tests.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// Authorisation server metadata with registration and the device grant.
    private static func metadata() throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"),
            registrationEndpoint: try EndpointURL("https://auth.example.org/register"),
            deviceAuthorizationEndpoint: try EndpointURL("https://auth.example.org/device_authorization"),
            grantTypesSupported: ["authorization_code", "refresh_token", "urn:ietf:params:oauth:grant-type:device_code"])
    }

    /// The failure `body` throws, or `nil`.
    private static func failure(_ body: () async throws(SignInFailure) -> Void) async -> SignInFailure? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}

/// A responder that answers from a list and records what it was asked.
final class ScriptedResponder: UIAResponder {
    /// The answers left and the requests seen.
    private let state: Mutex<ResponderState>

    /// A responder answering `answers` in order, then `.cancel`.
    init(answers: [UIAAnswer]) {
        state = Mutex(ResponderState(answers: answers))
    }

    /// The requests seen.
    var asked: [UIAStageRequest] {
        state.withLock { $0.asked }
    }

    /// Records `request` and answers the next scripted answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        state.withLock { state in
            state.asked.append(request)
            return state.answers.isEmpty ? .cancel : state.answers.removeFirst()
        }
    }
}

/// What a scripted responder holds.
private struct ResponderState {
    /// The answers left.
    var answers: [UIAAnswer]
    /// The requests seen.
    var asked: [UIAStageRequest] = []
}

/// A presenter that records the prompts it was given.
final class RecordingPresenter: DeviceGrantPresenter {
    /// The prompts shown.
    private let shown = Mutex<[DeviceGrantPrompt]>([])

    /// No prompts yet.
    init() {}

    /// The prompts shown.
    var prompts: [DeviceGrantPrompt] {
        shown.withLock { $0 }
    }

    /// Records `prompt`.
    func show(_ prompt: DeviceGrantPrompt) async {
        shown.withLock { $0.append(prompt) }
    }
}
