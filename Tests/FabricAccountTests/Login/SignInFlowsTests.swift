import FabricAPI
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricAccount

/// The sign-in executor over a scripted coordinator and browser (EI 1.9, ES 1.4.3). Weaker oracle: answers are
/// scripted from the specification; the integration suite runs the same flows against tuwunel.
struct SignInFlowsTests {
    /// A password sign-in asks for a refresh token (owner decision 11) and names no device, and its session carries
    /// the server's device, the issued refresh token and a schedule on the answer's `Date`.
    @Test func passwordSignInAsksForARefreshTokenAndNoDevice() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .login,
            .value(
                LoginResponse(
                    userId: try UserId("@alice:example.org"), accessToken: AccessToken("access-1"), refreshToken: RefreshToken("refresh-1"),
                    expiresInMs: 60_000, deviceId: try DeviceId("NEWDEVICE")),
                date: .known(ServerInstant(milliseconds: 5_000_000))))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let session = try await flows.signIn(user: .user("alice"), password: Passphrase("secret"), on: Self.homeserver)

        // Assert
        let body = try JSONDocument.parse(try #require(sender.requests(.login).first?.body)).root
        #expect(try body.decode(Bool.self, at: "refresh_token") == true)
        #expect(body["device_id"] == nil)
        #expect(session.deviceId == (try DeviceId("NEWDEVICE")))
        #expect(session.api == .legacy)
        #expect(session.tokens.refresh == .issued(RefreshToken("refresh-1")))
        #expect(
            TokenSchedule(lifetime: session.tokens.lifetime, issuedAt: session.tokens.issuedAt)
                == .scheduled(
                    RefreshSchedule(dueAt: ServerInstant(milliseconds: 5_030_000), expiresAt: ServerInstant(milliseconds: 5_060_000))))
    }

    /// Every legacy `POST /login` of a new sign-in (password, a login token from another device, single sign-on's
    /// login token) asks for a refresh token, and the session keeps the one the server issued with its lifetime,
    /// so the owner's refresher can renew it (owner decision 11, EI 1.9).
    @Test(arguments: LegacyLogin.allCases)
    func everyLegacyLoginAsksForARefreshTokenAndKeepsTheIssuedOne(_ login: LegacyLogin) async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.renewableLogin(device: "LEGACYDEVICE"))
        let browser = await ScriptedBrowser { request, _ in .success(.callback(Self.ssoCallback(answering: request, token: "sso-token"))) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let session: SignedInSession
        switch login {
        case .password:
            session = try await flows.signIn(user: .user("alice"), password: Passphrase("secret"), on: Self.homeserver)
        case .loginToken:
            session = try await flows.signIn(loginToken: "generated-token", on: Self.homeserver)
        case .singleSignOn:
            session = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        let bodies = try sender.requests(.login).map { try JSONDocument.parse(try #require($0.body)).root }
        #expect(bodies.count == 1)
        #expect(try bodies.map { try $0.decode(Bool.self, at: "refresh_token") } == [true])
        #expect(session.tokens.refresh == .issued(RefreshToken("refresh-1")))
        #expect(session.tokens.lifetime == TokenLifetime(milliseconds: 120_000))
    }

    /// A legacy sign-in records whether it used a password (DESIGN 3.24.2): a password login does, and a login token, from
    /// another device or single sign-on, does not, so Change Password asks only the first for its current password.
    @Test(arguments: LegacyLogin.allCases)
    func everyLegacyLoginRecordsWhetherItUsedAPassword(_ login: LegacyLogin) async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.renewableLogin(device: "LEGACYDEVICE"))
        let browser = await ScriptedBrowser { request, _ in .success(.callback(Self.ssoCallback(answering: request, token: "sso-token"))) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let session: SignedInSession
        switch login {
        case .password:
            session = try await flows.signIn(user: .user("alice"), password: Passphrase("secret"), on: Self.homeserver)
        case .loginToken:
            session = try await flows.signIn(loginToken: "generated-token", on: Self.homeserver)
        case .singleSignOn:
            session = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        #expect(session.signIn == (login == .password ? .password : .withoutPassword))
        #expect(AccountGrant.member(session).signIn == session.signIn)
    }

    /// Same-device re-login of a soft-logged-out account (password, or single sign-on's login token) asks for a
    /// refresh token for the account's device; the refresher adopts the issued one with the pair, and the next
    /// renewal spends it (`POST /refresh`), so the resumed session renews silently (owner decision 11, EI 1.11).
    @Test(.scratchDirectory, arguments: [LegacyLogin.password, .singleSignOn])
    func sameDeviceReloginAsksForARefreshTokenThatTheRefresherRenewsWith(_ login: LegacyLogin) async throws {
        // Arrange
        let fixture = try await RefresherFixture.make()
        let active = try await fixture.registryRow()
        _ = try await fixture.registry.transition(fixture.account, from: active.sequence, to: .softLoggedOut(.serverRequested))
        let account = try await fixture.registryRow()
        let keys = DeviceIdentityKeys(ed25519: "edKeyOfAlice", curve25519: "curveKeyOfAlice")
        fixture.sender.script(.login, Self.renewableLogin(device: account.deviceId.rawValue))
        fixture.sender.script(.queryKeys, .value(try Self.ownKeys(of: account, keys)))
        fixture.sender.script(.refresh, RefresherFixture.refreshed("access-2", "refresh-2"))
        let browser = await ScriptedBrowser { request, _ in .success(.callback(Self.ssoCallback(answering: request, token: "sso-token"))) }
        let flows = await Self.flows(sender: fixture.sender, browser: browser)
        let method: ReauthMethod =
            switch login {
            case .password, .loginToken: .password(Passphrase("secret"))
            case .singleSignOn: .sso(.homeserverChoice)
            }

        // Act
        let outcome = try await flows.reauthenticate(account, with: method, keys: keys, refresher: fixture.refresher, registry: fixture.registry)
        let adopted = try await fixture.row()
        let renewal = await fixture.refresher.refresh(after: adopted.generation)
        let renewed = try await fixture.row()

        // Assert
        let body = try JSONDocument.parse(try #require(fixture.sender.requests(.login).first?.body)).root
        let spent = try fixture.sender.requests(.refresh).map { try JSONDocument.parse(try #require($0.body)).root.decode(String.self, at: "refresh_token") }
        #expect(try body.decode(Bool.self, at: "refresh_token") == true)
        #expect(try body.decode(String.self, at: "device_id") == account.deviceId.rawValue)
        #expect(outcome == .resumed(try CredentialGeneration(1)))
        #expect(adopted.refresh == .issued(RefreshToken("refresh-1")))
        #expect(renewal == .refreshed(try CredentialGeneration(2)))
        #expect(spent == ["refresh-1"])
        #expect(renewed.access == AccessToken("access-2"))
        #expect(try await fixture.stage() == .active)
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

    /// SSO opens the redirect with the bundle-identifier callback naming the attempt and exchanges the callback's
    /// `loginToken` once as `m.login.token`.
    @Test func ssoExchangesTheCallbackLoginTokenOnce() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.ssoLogin)
        let browser = await ScriptedBrowser { request, _ in .success(.callback(Self.ssoCallback(answering: request, token: "token-1"))) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let session = try await flows.signInWithSSO(on: Self.homeserver, provider: .identityProvider("oidc-1"))

        // Assert
        let presented = await browser.presented
        #expect(presented.count == 1)
        let redirect = presented.first.flatMap { ScriptedBrowser.query("redirectUrl", of: $0.url) }
        #expect(redirect?.hasPrefix("\(Channel.tests.bundleIdentifier):/sso/callback?attempt=") == true)
        let attempt = redirect.flatMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "attempt" }?.value }
        #expect(presented.first?.completion == .callback(scheme: Channel.tests.bundleIdentifier, claim: CallbackClaim(name: "attempt", value: attempt ?? "")))
        #expect(presented.first?.url.path() == "/_matrix/client/v3/login/sso/redirect/oidc-1")
        let body = try JSONDocument.parse(try #require(sender.requests(.login).first?.body)).root
        #expect(try body.decode(String.self, at: "type") == "m.login.token")
        #expect(try body.decode(String.self, at: "token") == "token-1")
        #expect(sender.requests(.login).count == 1)
        #expect(session.deviceId == (try DeviceId("SSODEVICE")))
    }

    /// The server's sign-in limit answers the exchange of the callback's `loginToken` (429 `M_LIMIT_EXCEEDED`): Synapse
    /// applies its per-account limit after it spent the token, so the exchange is never sent again (lead's order
    /// sign-in-finish-is-single-use); the sign-in ends with the server's wait, which the page shows, and the person's next
    /// attempt goes through the browser for a new token.
    @Test func ssoExchangeRefusedByTheRateLimitIsNotSentAgain() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, .failure(.rateLimited(retryAfter: .seconds(4))))
        sender.script(.login, Self.ssoLogin)
        let browser = await ScriptedBrowser { request, _ in .success(.callback(Self.ssoCallback(answering: request, token: "token-1"))) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .identityProvider("oidc-1"))
        }

        // Assert
        #expect(failure == .network(.rateLimited(retryAfter: .seconds(4))))
        #expect(await browser.presented.count == 1)
        #expect(sender.requests(.login).count == 1)
    }

    /// A password sign-in the server's limit refuses is not resent: the person sees the server's wait and decides
    /// (a wrong password resent after the wait would only be refused again).
    @Test func passwordSignInRefusedByTheRateLimitIsNotResent() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, .failure(.rateLimited(retryAfter: .seconds(4))))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.signIn(user: .user("alice"), password: Passphrase("secret"), on: Self.homeserver)
        }

        // Assert
        #expect(failure == .network(.rateLimited(retryAfter: .seconds(4))))
        #expect(sender.requests(.login).count == 1)
    }

    /// Every SSO attempt names a fresh identifier of at least 128 bits of URL-safe text in its `redirectUrl`
    /// (sso_login.md, security consideration 2), so two attempts never share one.
    @Test func ssoRedirectCarriesAFreshAttemptIdentifier() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.ssoLogin, times: 2)
        let browser = await ScriptedBrowser { request, index in .success(.callback(Self.ssoCallback(answering: request, token: "token-\(index)"))) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)

        // Assert
        let redirects = await browser.presented.compactMap { ScriptedBrowser.query("redirectUrl", of: $0.url) }
        let attempts = redirects.compactMap { URLComponents(string: $0)?.queryItems?.first { $0.name == "attempt" }?.value }
        #expect(redirects.count == 2)
        #expect(redirects.allSatisfy { $0.hasPrefix("\(Channel.tests.bundleIdentifier):/sso/callback?attempt=") })
        #expect(attempts.count == 2)
        #expect(attempts.allSatisfy { $0.count >= 22 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } })
        #expect(Set(attempts).count == 2)
        #expect(sender.requests(.login).count == 2)
    }

    /// A callback without the attempt's identifier (another process or page opening Fabric's callback with a token
    /// of its own) is never exchanged: the sheet opens again, and when no callback of the attempt arrives the
    /// sign-in ends as an invalid callback without any `POST /login`.
    @Test func ssoCallbackWithoutTheAttemptIdentifierIsNeverExchanged() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.ssoLogin)
        let browser = await ScriptedBrowser { _, _ in .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback?loginToken=attacker-token")!)) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        let presented = await browser.presented
        #expect(failure == .callbackInvalid)
        #expect(presented.count == 3)
        #expect(sender.requests(.login).isEmpty)
    }

    /// A callback naming another attempt's identifier is ignored and the sheet opens again; only the callback of the
    /// waiting attempt is exchanged. An identifier is single use: replaying the first attempt's callback during a
    /// later attempt exchanges nothing more.
    @Test func ssoCallbackWithAnotherAttemptsIdentifierIsNeverExchanged() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.ssoLogin, times: 3)
        let first = Mutex<URL?>(nil)
        let browser = await ScriptedBrowser { request, index in
            let own = Self.ssoCallback(answering: request, token: "token-\(index)")
            switch index {
            case 0:
                first.withLock { $0 = own }
                return .success(.callback(own))
            case 1:
                return .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback?attempt=another-attempt&loginToken=attacker-token")!))
            case 2:
                return .success(.callback(own))
            default:
                return .success(.callback(first.withLock { $0 } ?? own))
            }
        }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        let replay = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        let tokens = try sender.requests(.login).map { try JSONDocument.parse(try #require($0.body)).root.decode(String.self, at: "token") }
        #expect(tokens == ["token-0", "token-2"])
        let presented = await browser.presented
        #expect(replay == .callbackInvalid)
        #expect(presented.count == 6)
    }

    /// A callback that carries the attempt's identifier and a token but comes back to the OAuth path is not an SSO
    /// callback and is never exchanged.
    @Test func ssoCallbackOnTheOAuthPathIsNeverExchanged() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.ssoLogin)
        let browser = await ScriptedBrowser { request, _ in
            var callback = URLComponents(url: Self.ssoCallback(answering: request, token: "token-1"), resolvingAgainstBaseURL: false)
            callback?.path = "/oauth/callback"
            return .success(.callback(callback?.url ?? URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback")!))
        }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        }

        // Assert
        let presented = await browser.presented
        #expect(failure == .callbackInvalid)
        #expect(presented.count == 3)
        #expect(sender.requests(.login).isEmpty)
    }

    /// A callback of the attempt with no `loginToken`, then one with an empty `loginToken`, is ignored each time and
    /// never exchanged; the attempt's callback with a token that follows is the one exchanged.
    @Test func ssoCallbackWithAMissingOrEmptyLoginTokenIsNeverExchanged() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, Self.ssoLogin)
        let browser = await ScriptedBrowser { request, index in
            let redirect = URL(string: ScriptedBrowser.query("redirectUrl", of: request.url) ?? "")
            let callbacks = [redirect, Self.ssoCallback(answering: request, token: ""), Self.ssoCallback(answering: request, token: "token-2")]
            return .success(.callback(callbacks[min(index, 2)] ?? URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback")!))
        }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)

        // Assert
        let tokens = try sender.requests(.login).map { try JSONDocument.parse(try #require($0.body)).root.decode(String.self, at: "token") }
        let presented = await browser.presented
        #expect(tokens == ["token-2"])
        #expect(presented.count == 3)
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
            return .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?state=\(returned)&code=code-\(index)")!))
        }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let session = try await flows.signInWithOAuth(metadata: try Self.metadata(), on: Self.homeserver)

        // Assert
        let presented = await browser.presented
        let exchanges = sender.requests(.oauthToken).map(\.text)
        #expect(presented.count == 2)
        #expect(
            presented.map(\.completion) == presented.map {
                .callback(scheme: Channel.tests.bundleIdentifier, claim: CallbackClaim(name: "state", value: ScriptedBrowser.query("state", of: $0.url) ?? ""))
            })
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

    /// The scope an OAuth sign-in asks for follows the versions the server's discovery advertised (audit test-strength-3,
    /// B21): a server advertising up to v1.14 gets MSC2967's names in the authorisation URL and in the device grant's
    /// request, one advertising v1.15 the specification's; a server this executor never discovered gets the
    /// specification's.
    @Test(arguments: [(["v1.14"], "urn:matrix:org.matrix.msc2967.client:"), (["v1.15"], "urn:matrix:client:")])
    func theScopeFollowsTheVersionsDiscoveryFound(versions: [String], prefix: String) async throws {
        // Arrange
        let sender = ScriptedSender()
        let device = LastDevice()
        sender.script(.getVersions, .value(SupportedVersions(versions: versions)))
        sender.script(.getAuthMetadata, .value(try Self.metadata()))
        sender.script(.getLoginFlows, .failure(.rejected(.unrecognized, status: 404)))
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")), times: 2)
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(.getTokenOwner, Self.owner(of: device))
        sender.script(
            .oauthDeviceAuthorization,
            .value(
                DeviceAuthorizationResponse(
                    deviceCode: DeviceCode("device-code-1"), userCode: "BCDFG-HJKLM", verificationURI: "https://auth.example.org/device",
                    expiresIn: 600, interval: 1)))
        sender.script(.oauthToken, .failure(.rejected(.oauth(.accessDenied), status: 400)))
        let browser = await ScriptedBrowser { request, index in Self.codeCallback(answering: request, index: index, device: device) }
        let time = ManualTimeSource()
        let flows = await Self.flows(sender: sender, browser: browser, time: time)
        let undiscovered = await Self.flows(sender: ScriptedSender(), browser: browser, time: time)

        // Act
        let metadata = try Self.metadata()
        let discovered = await flows.discover(.url(Self.homeserver))
        _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
        let grant = Task { () async -> OAuthFailure? in
            do throws(OAuthFailure) {
                _ = try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: RecordingPresenter())
                return nil
            } catch {
                return error
            }
        }
        await time.continuous.sleepers(atLeast: 1)
        await time.advance(by: .seconds(1))
        let grantEnd = await grant.value
        let presented = await browser.presented.compactMap { ScriptedBrowser.query("scope", of: $0.url) }
        let grantScope = sender.requests(.oauthDeviceAuthorization).first.flatMap { URLComponents(string: "form:?" + $0.text) }?.queryItems?
            .first { $0.name == "scope" }?.value
        let fallback = await undiscovered.scopeNames(on: Self.homeserver)

        // Assert
        guard case .ready = discovered else {
            Issue.record("discovery did not reach a profile: \(discovered)")
            return
        }
        #expect(presented.count == 1)
        #expect(presented.allSatisfy { $0.split(separator: " ").allSatisfy { $0.hasPrefix(prefix) } })
        #expect(grantScope?.split(separator: " ").allSatisfy { $0.hasPrefix(prefix) } == true)
        #expect(grantEnd == .denied(.accessDenied))
        #expect(fallback == .stable)
    }

    /// Only callbacks of other attempts come back, three times: the sign-in ends as answers meant for another sign-in,
    /// not as a callback Fabric cannot read, and no code is exchanged (audit test-strength-3, B19).
    @Test func onlyCallbacksOfAnotherAttemptEndAsAnswersForAnotherSignIn() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        let browser = await ScriptedBrowser { _, index in
            .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?state=stale-\(index)&code=code-\(index)")!))
        }
        let flows = await Self.flows(sender: sender, browser: browser)
        let metadata = try Self.metadata()

        // Act
        let failure: OAuthFailure?
        do throws(OAuthFailure) {
            _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
            failure = nil
        } catch {
            failure = error
        }

        // Assert
        #expect(failure == .callbackOfAnotherAttempt)
        #expect(await browser.presented.count == 3)
        #expect(sender.requests(.oauthToken).isEmpty)
    }

    /// Every authorisation flow registers a new client at its start (client-server API, "Client registration"),
    /// so a second sign-in on the same executor does not reuse the first flow's `client_id`: its attempt, its token
    /// request and its session carry the second registration's.
    @Test func everyAuthorisationFlowRegistersANewClient() async throws {
        // Arrange
        let sender = ScriptedSender()
        let device = LastDevice()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-2")))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")), times: 2)
        sender.script(.getTokenOwner, Self.owner(of: device), times: 2)
        let browser = await ScriptedBrowser { request, index in Self.codeCallback(answering: request, index: index, device: device) }
        let flows = await Self.flows(sender: sender, browser: browser)
        let metadata = try Self.metadata()

        // Act
        let first = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
        let second = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)

        // Assert
        let presentedClients = await browser.presented.map { ScriptedBrowser.query("client_id", of: $0.url) }
        let exchanges = sender.requests(.oauthToken).map(\.text)
        #expect(sender.requests(.oauthRegister).count == 2)
        #expect(presentedClients == ["client-1", "client-2"])
        #expect(exchanges.count == 2)
        #expect(exchanges.last?.contains("client_id=client-2") == true)
        #expect(first.api == .oauth(OAuthSession(metadata: metadata, clientId: "client-1")))
        #expect(second.api == .oauth(OAuthSession(metadata: metadata, clientId: "client-2")))
    }

    /// A device grant after a code grant on the same executor is a new flow and registers again; its device
    /// authorisation, its polling and its session use the new `client_id`.
    @Test func deviceGrantAfterACodeGrantRegistersAgain() async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        let device = LastDevice()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-2")))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")), times: 2)
        sender.script(.getTokenOwner, Self.owner(of: device))
        sender.script(
            .oauthDeviceAuthorization,
            .value(
                DeviceAuthorizationResponse(
                    deviceCode: DeviceCode("device-code-1"), userCode: "BCDFG-HJKLM", verificationURI: "https://auth.example.org/device",
                    expiresIn: 600, interval: 1)))
        sender.script(
            .getTokenOwner,
            .computed {
                let form = sender.requests(.oauthDeviceAuthorization).first.flatMap { URLComponents(string: "form:?" + $0.text) }
                let scope = form?.queryItems?.first { $0.name == "scope" }?.value?.components(separatedBy: "device:").last
                return .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: scope.flatMap { try? DeviceId($0) }))
            })
        let browser = await ScriptedBrowser { request, index in Self.codeCallback(answering: request, index: index, device: device) }
        let flows = await Self.flows(sender: sender, browser: browser, time: time)
        let metadata = try Self.metadata()
        _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)

        // Act
        let session = try await withThrowingTaskGroup(of: SignedInSession?.self) { group -> SignedInSession? in
            group.addTask { try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: RecordingPresenter()) }
            await time.continuous.sleepers(atLeast: 1)
            await time.advance(by: .seconds(1))
            return try await group.next() ?? nil
        }

        // Assert
        #expect(sender.requests(.oauthRegister).count == 2)
        #expect(sender.requests(.oauthDeviceAuthorization).first?.text.contains("client_id=client-2") == true)
        #expect(sender.requests(.oauthToken).last?.text.contains("client_id=client-2") == true)
        #expect(session?.api == .oauth(OAuthSession(metadata: metadata, clientId: "client-2")))
    }

    /// A flow the user cancelled in the browser sheet is over; trying again is a new flow that registers a new
    /// client and exchanges its code with it.
    @Test func cancelledFlowThenRetryRegistersAgain() async throws {
        // Arrange
        let sender = ScriptedSender()
        let device = LastDevice()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-2")))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(.getTokenOwner, Self.owner(of: device))
        let browser = await ScriptedBrowser { request, index in
            index == 0 ? .failure(.cancelledByUser) : Self.codeCallback(answering: request, index: index, device: device)
        }
        let flows = await Self.flows(sender: sender, browser: browser)
        let metadata = try Self.metadata()

        // Act
        let cancelled: OAuthFailure?
        do throws(OAuthFailure) {
            _ = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)
            cancelled = nil
        } catch {
            cancelled = error
        }
        let retried = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)

        // Assert
        let presentedClients = await browser.presented.map { ScriptedBrowser.query("client_id", of: $0.url) }
        #expect(cancelled == .cancelled)
        #expect(sender.requests(.oauthRegister).count == 2)
        #expect(presentedClients == ["client-1", "client-2"])
        #expect(sender.requests(.oauthToken).map { $0.text.contains("client_id=client-2") } == [true])
        #expect(retried.api == .oauth(OAuthSession(metadata: metadata, clientId: "client-2")))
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
        let (session, pauses) = await ClockDriver.run(on: time) { () async -> SignedInSession? in
            try? await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: presenter)
        }

        // Assert
        #expect(presenter.prompts.map(\.userCode) == ["BCDFG-HJKLM"])
        #expect(sender.requests(.oauthToken).count == 3)
        #expect(sender.requests(.oauthToken).allSatisfy { $0.text.contains("device_code=device-code-1") })
        #expect(session?.tokens.access == AccessToken("access-1"))
        #expect(pauses == [.seconds(2), .seconds(2), .seconds(7)])
        #expect(time.continuous.now.offset == .seconds(11))
    }

    /// A poll of the device grant fails for a reason that can pass (502, no connection, an answer lost after it was sent,
    /// the server's limit) between "still pending" and the approval (audit once-and-order-3, N-1): the grant keeps
    /// polling on the server's 2 s interval and signs in with the approval the person gave; the prompt was shown once.
    @Test(arguments: [
        NetworkFailure.serverUnavailable(status: 502), .connectivity(.noPath), .outcomeUnknown(.connectionLostAfterSend),
        .rateLimited(retryAfter: .seconds(1)),
    ])
    func aDeviceGrantPollThatFailsForAPassingReasonPollsAgain(failure: NetworkFailure) async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        try Self.scriptDeviceGrant(sender, expiresIn: 600)
        sender.script(.oauthToken, .failure(.rejected(.oauth(.authorizationPending), status: 400)))
        sender.script(.oauthToken, .failure(failure))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        let presenter = RecordingPresenter()
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }, time: time)
        let metadata = try Self.metadata()

        // Act
        let (result, pauses) = await Self.grant(on: time, polls: 3) { () async throws(OAuthFailure) -> SignedInSession in
            try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: presenter)
        }

        // Assert
        #expect((try? result.get())?.tokens.access == AccessToken("access-1"))
        #expect(pauses == [.seconds(2), .seconds(2), .seconds(2)])
        #expect(sender.requests(.oauthToken).count == 3)
        #expect(presenter.prompts.count == 1)
    }

    /// What the polls after a lost answer meet (lead's decision on sign-in-finish-is-single-use, 2), and how the grant
    /// ends: the lost answer may have carried the tokens, which spends the code.
    enum AfterALostPoll: CaseIterable, CustomTestStringConvertible {
        /// Pending, then the tokens: the code was unspent, and the person approved later.
        case pendingThenTokens
        /// The tokens: the lost answer was not the one with the tokens.
        case tokens
        /// `invalid_grant`: the code was spent, maybe on the lost answer.
        case invalidGrant
        /// `expired_token`: as `invalid_grant`, never "the code expired".
        case expiredToken
        /// Pending, then `invalid_grant`: the pending answer showed the code unspent after the loss, so the refusal is the
        /// server's own, as without a loss.
        case pendingThenInvalidGrant
        /// Lost again until the code's life ends before any answer.
        case lostUntilTheCodesLifeEnds

        var testDescription: String {
            switch self {
            case .pendingThenTokens: "pending, then the tokens"
            case .tokens: "the tokens"
            case .invalidGrant: "invalid_grant"
            case .expiredToken: "expired_token"
            case .pendingThenInvalidGrant: "pending, then invalid_grant"
            case .lostUntilTheCodesLifeEnds: "lost until the code's life ends"
            }
        }

        /// The answers after the lost one.
        var answers: [ScriptedAnswer] {
            let tokens = ScriptedAnswer.value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer"))
            let pending = ScriptedAnswer.failure(.rejected(.oauth(.authorizationPending), status: 400))
            let invalid = ScriptedAnswer.failure(.rejected(.oauth(.invalidGrant), status: 400))
            return switch self {
            case .pendingThenTokens: [pending, tokens]
            case .tokens: [tokens]
            case .invalidGrant: [invalid]
            case .expiredToken: [.failure(.rejected(.oauth(.expiredToken), status: 400))]
            case .pendingThenInvalidGrant: [pending, invalid]
            case .lostUntilTheCodesLifeEnds: [.failure(.outcomeUnknown(.timedOutAfterSend))]
            }
        }

        /// How the grant ends: signed in (`nil`), or the failure.
        var end: OAuthFailure? {
            switch self {
            case .pendingThenTokens, .tokens: nil
            case .invalidGrant, .expiredToken, .lostUntilTheCodesLifeEnds: .finishUncertain
            case .pendingThenInvalidGrant: .exchange(.rejected(.oauth(.invalidGrant), status: 400))
            }
        }
    }

    /// A poll's answer is lost after "still pending"; the grant polls again at the server's 2 s pace and ends as the next
    /// answers say: signed in after pending or the tokens; the uncertain end (never an expired code) after the code is
    /// refused or its life ends with no answer since the loss; the server's own refusal once a pending answer showed the
    /// code unspent. In the last order the code's life is 7 s, so the lost poll at 6 s is the last.
    @Test(arguments: AfterALostPoll.allCases)
    func aDeviceGrantAfterALostAnswerEndsUncertainOnlyWhenTheCodeIsRefused(after order: AfterALostPoll) async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        try Self.scriptDeviceGrant(sender, expiresIn: order == .lostUntilTheCodesLifeEnds ? 7 : 600)
        sender.script(.oauthToken, .failure(.rejected(.oauth(.authorizationPending), status: 400)))
        sender.script(.oauthToken, .failure(.outcomeUnknown(.connectionLostAfterSend)))
        for answer in order.answers {
            sender.script(.oauthToken, answer, times: order == .lostUntilTheCodesLifeEnds ? 2 : 1)
        }
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }, time: time)
        let metadata = try Self.metadata()
        let polls = 2 + (order == .lostUntilTheCodesLifeEnds ? 1 : order.answers.count)

        // Act
        let (result, pauses) = await Self.grant(on: time, polls: polls) { () async throws(OAuthFailure) -> SignedInSession in
            try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: RecordingPresenter())
        }

        // Assert
        switch (result, order.end) {
        case (.success(let session), nil):
            #expect(session.tokens.access == AccessToken("access-1"))
        case (.failure(let failure), let end?):
            #expect(failure == end)
        default:
            Issue.record("the grant ended as \(result), not as \(String(describing: order.end))")
        }
        #expect(pauses == Array(repeating: .seconds(2), count: polls))
        #expect(sender.requests(.oauthToken).count == polls)
    }

    /// Every poll never reaches the server until the code's own lifetime (7 s, polled every 2 s) ends: the grant polls at
    /// 2, 4 and 6 s, and ends as an expired code, the same end as a person who never approved; it never ends earlier.
    @Test func aDeviceGrantWhosePollsKeepFailingEndsWhenTheCodeExpires() async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        try Self.scriptDeviceGrant(sender, expiresIn: 7)
        sender.script(.oauthToken, .failure(.connectivity(.noPath)), times: 5)
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }, time: time)
        let metadata = try Self.metadata()

        // Act
        let (result, pauses) = await Self.grant(on: time, polls: 3) { () async throws(OAuthFailure) -> SignedInSession in
            try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: RecordingPresenter())
        }

        // Assert
        guard case .failure(let failure) = result else {
            Issue.record("the grant signed in")
            return
        }
        #expect(failure == .deviceGrantExpired)
        #expect(pauses == [.seconds(2), .seconds(2), .seconds(2)])
        #expect(sender.requests(.oauthToken).count == 3)
    }

    /// A final answer ends the grant at once: the server refuses the device code (`invalid_grant`), and nothing is polled
    /// again.
    @Test func aDeviceGrantRefusedForGoodEndsAtOnce() async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        try Self.scriptDeviceGrant(sender, expiresIn: 600)
        sender.script(.oauthToken, .failure(.rejected(.oauth(.invalidGrant), status: 400)))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }, time: time)
        let metadata = try Self.metadata()

        // Act
        let (result, pauses) = await Self.grant(on: time, polls: 1) { () async throws(OAuthFailure) -> SignedInSession in
            try await flows.signInWithDeviceGrant(metadata: metadata, on: Self.homeserver, presenter: RecordingPresenter())
        }

        // Assert
        guard case .failure(let failure) = result else {
            Issue.record("the grant signed in")
            return
        }
        #expect(failure == .exchange(.rejected(.oauth(.invalidGrant), status: 400)))
        #expect(pauses == [.seconds(2)])
        #expect(sender.requests(.oauthToken).count == 1)
    }

    /// Scripts a device grant's start: the client registration, a device authorisation polled every 2 s whose code lives
    /// `expiresIn` seconds, and `whoami` naming the scope's device.
    private static func scriptDeviceGrant(_ sender: ScriptedSender, expiresIn: Int64) throws {
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")))
        sender.script(
            .oauthDeviceAuthorization,
            .value(
                DeviceAuthorizationResponse(
                    deviceCode: DeviceCode("device-code-1"), userCode: "BCDFG-HJKLM", verificationURI: "https://auth.example.org/device",
                    expiresIn: expiresIn, interval: 2)))
        sender.script(
            .getTokenOwner,
            .computed {
                let form = sender.requests(.oauthDeviceAuthorization).first.flatMap { URLComponents(string: "form:?" + $0.text) }
                let scope = form?.queryItems?.first { $0.name == "scope" }?.value?.components(separatedBy: "device:").last
                return .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: scope.flatMap { try? DeviceId($0) }))
            })
    }

    /// Runs a device grant while a driver moves `time` through `polls` waits of the grant, each to its deadline; a wait
    /// after them is an issue and cancels the grant. The driver is cancelled when the grant ends, so neither a missing nor
    /// an extra poll leaves the test waiting.
    private static func grant(
        on time: ManualTimeSource, polls: Int, _ body: @escaping @Sendable () async throws(OAuthFailure) -> SignedInSession
    ) async -> (Result<SignedInSession, OAuthFailure>, [Duration]) {
        let work = Task { () async -> Result<SignedInSession, OAuthFailure> in
            do throws(OAuthFailure) {
                return .success(try await body())
            } catch {
                return .failure(error)
            }
        }
        let driver = Task { () async -> [Duration] in
            var waited: [Duration] = []
            for _ in 0..<polls {
                guard await time.continuous.sleepers(atLeast: 1) == .reached, let next = time.continuous.nextDeadline else {
                    return waited
                }
                waited.append(next.after)
                await time.advance(by: next.after)
            }
            if await time.continuous.sleepers(atLeast: 1) == .reached {
                Issue.record("the grant waited again after the \(polls) polls expected")
                work.cancel()
            }
            return waited
        }
        let result = await work.value
        driver.cancel()
        return (result, await driver.value)
    }

    /// Legacy registration answers its UIA flow in order (registration token from the user, terms from the user,
    /// dummy at once), asks for a refresh token in every request (owner decision 11) and signs in the new device
    /// with the one the server issued.
    @Test func registrationAnswersTokenTermsAndDummyInOrder() async throws {
        // Arrange
        let sender = ScriptedSender()
        let session = try UIASessionID("uia-1")
        let flow = [UIAFlow(stages: [.registrationToken, .terms, .dummy])]
        let params = try TermsFixtures.validParams()
        sender.script(.register, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flow, params: params))))
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flow, completed: [.registrationToken], params: params))))
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: flow, completed: [.registrationToken, .terms]))))
        sender.script(
            .register,
            .value(
                RegisterResponse(
                    userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), refreshToken: RefreshToken("refresh-1"),
                    expiresInMs: 120_000, deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [.registrationToken("token-1"), .acceptedTerms])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let signedIn = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)

        // Assert
        let stages = try sender.requests(.register).map { request -> String? in
            let root = try JSONDocument.parse(try #require(request.body)).root
            return root["auth"].flatMap { try? $0.decode(String.self, at: "type") }
        }
        let refreshAsked = try sender.requests(.register).map { try JSONDocument.parse(try #require($0.body)).root.decode(Bool.self, at: "refresh_token") }
        #expect(stages == [nil, "m.login.registration_token", "m.login.terms", "m.login.dummy"])
        #expect(refreshAsked == [true, true, true, true])
        #expect(responder.asked.map(\.step) == [.collectRegistrationToken, .acceptTerms(try TermsFixtures.validPolicies())])
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
        #expect(signedIn.tokens.refresh == .issued(RefreshToken("refresh-1")))
        #expect(signedIn.tokens.lifetime == TokenLifetime(milliseconds: 120_000))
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

    /// A registration the server refuses with `M_WEAK_PASSWORD`, before or after its UIA stages, ends as its own
    /// typed failure rather than a generic network refusal, so the form can ask for another password.
    @Test func serverWeakPasswordRefusalOfARegistrationIsWeakPassword() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.register, .failure(.rejected(.weakPassword, status: 400)))
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })
        let password = try StrongPassword("Bob-secret-1")

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.register(username: "bob", password: password, on: Self.hosts, responder: ScriptedResponder(answers: []))
        }

        // Assert
        #expect(failure == .weakPassword)
    }

    /// Registration whose terms policy has no version ends with the typed error before anything is asked: no
    /// request carries an `m.login.terms` answer, and no further `/register` is sent.
    @Test func registrationWithInvalidTermsStopsWithAnError() async throws {
        // Arrange
        let sender = ScriptedSender()
        let challenge = UIAChallenge(
            session: try UIASessionID("uia-2"), flows: [UIAFlow(stages: [.terms, .dummy])], params: try TermsFixtures.versionlessParams())
        sender.script(.register, .failure(.interactiveAuthRequired(challenge)), times: 3)
        let responder = ScriptedResponder(answers: [.acceptedTerms, .acceptedTerms])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let failure = await Self.failure { () async throws(SignInFailure) in
            _ = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)
        }

        // Assert
        let stages = try sender.requests(.register).map { request -> String? in
            let root = try JSONDocument.parse(try #require(request.body)).root
            return root["auth"].flatMap { try? $0.decode(String.self, at: "type") }
        }
        #expect(failure == .interactiveAuthentication(.invalidParameters(TermsFixtures.versionlessProblem)))
        #expect(stages == [nil])
        #expect(responder.asked.isEmpty)
    }

    /// Registration whose terms stage lists no policy submits `m.login.terms` once, with the session and nothing
    /// else, without asking the user, and the account is created; terms without a `policies` key stop before anything
    /// is asked or submitted.
    @Test func registrationWithEmptyTermsSubmitsTheStageOnceWithoutAsking() async throws {
        // Arrange
        let sender = ScriptedSender()
        let challenge = UIAChallenge(session: try UIASessionID("uia-3"), flows: [UIAFlow(stages: [.terms])], params: try TermsFixtures.emptyParams())
        sender.script(.register, .failure(.interactiveAuthRequired(challenge)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let refusing = ScriptedSender()
        let policyless = UIAChallenge(session: try UIASessionID("uia-4"), flows: [UIAFlow(stages: [.terms])], params: try TermsFixtures.policylessParams())
        refusing.script(.register, .failure(.interactiveAuthRequired(policyless)), times: 2)
        let responder = ScriptedResponder(answers: [])
        let browser = await ScriptedBrowser { _, _ in .failure(.presentationUnavailable) }

        // Act
        let signedIn = try await Self.flows(sender: sender, browser: browser).register(
            username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)
        let stopped = await Self.failure { () async throws(SignInFailure) in
            _ = try await Self.flows(sender: refusing, browser: browser).register(
                username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)
        }

        // Assert
        let auths = try sender.requests(.register).map { try Self.json($0)["auth"]?.value() as JSONValue? }
        #expect(auths == [nil, ["type": "m.login.terms", "session": "uia-3"]])
        #expect(responder.asked.isEmpty)
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
        #expect(stopped == .interactiveAuthentication(.invalidParameters(.terms(.policiesMissing))))
        #expect(refusing.requests(.register).count == 1)
    }

    /// Registration on a server whose only flow needs a phone number: the user's number goes to
    /// `/register/msisdn/requestToken` with a fresh client secret and `send_attempt` 1, the code they type is posted
    /// to the answer's `submit_url` with that session ID and secret, and the stage is submitted as `m.login.msisdn`
    /// whose `threepid_creds` carry the same session ID and client secret.
    @Test func registrationPhoneStageRequestsTokenSubmitsCodeThenThreepidCreds() async throws {
        // Arrange
        let sender = ScriptedSender()
        let session = try UIASessionID("uia-phone")
        let submitURL = "https://example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token"
        sender.script(.register, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-1", submitUrl: submitURL)))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let number = try PhoneNumber(country: "GB", number: "07700900123")
        let responder = ScriptedResponder(answers: [.phoneNumber(number), .phoneCode(try ValidationCode("123456"))])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let signedIn = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)

        // Assert
        let tokenRequest = try Self.json(try #require(sender.requests(.requestTokenToRegisterMSISDN).first))
        let secret = try tokenRequest.decode(String.self, at: "client_secret")
        #expect(try tokenRequest.decode(String.self, at: "country") == "GB")
        #expect(try tokenRequest.decode(String.self, at: "phone_number") == "07700900123")
        #expect(try tokenRequest.decode(Int64.self, at: "send_attempt") == 1)
        #expect(secret.count == 32)
        let submission = try #require(sender.requests(.submitValidationToken).first)
        #expect(submission.location == .absolute(try EndpointURL(submitURL)))
        #expect(submission.scope == .anonymous(Self.homeserver))
        let code = try Self.json(submission)
        #expect(try code.decode(String.self, at: "sid") == "sid-1")
        #expect(try code.decode(String.self, at: "client_secret") == secret)
        #expect(try code.decode(String.self, at: "token") == "123456")
        let registrations = sender.requests(.register)
        #expect(registrations.count == 2)
        let lastRegistration = try #require(registrations.last)
        let auth = try #require(try Self.json(lastRegistration)["auth"])
        #expect(try auth.decode(String.self, at: "type") == "m.login.msisdn")
        #expect(try auth.decode(String.self, at: "session") == "uia-phone")
        let credentials = try #require(auth["threepid_creds"])
        #expect(try credentials.decode(String.self, at: "sid") == "sid-1")
        #expect(try credentials.decode(String.self, at: "client_secret") == secret)
        #expect(responder.asked.map(\.step).first == .collectPhoneNumber)
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
    }

    /// A wrong code (`success: false` from a server before v1.18, `M_TOKEN_INCORRECT` from a later one) is the typed
    /// wrong-code outcome of every code submission: it asks for the code again with `M_THREEPID_AUTH_FAILED` attached
    /// and keeps the session; the right code then completes the stage.
    @Test func registrationPhoneStageWrongCodeAsksAgain() async throws {
        // Arrange
        let sender = ScriptedSender()
        let session = try UIASessionID("uia-phone")
        let incorrect = MatrixErrorKind.unrecognizedCode(try ErrorCode("M_TOKEN_INCORRECT"))
        sender.script(.register, .failure(.interactiveAuthRequired(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-1", submitUrl: "https://example.org/submit")))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: false)))
        sender.script(.submitValidationToken, .failure(.rejected(incorrect, status: 400)))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")), .phoneCode(try ValidationCode("111111")),
            .phoneCode(try ValidationCode("222222")), .phoneCode(try ValidationCode("123456")),
        ])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        _ = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)

        // Assert
        let codes = try sender.requests(.submitValidationToken).map { try Self.json($0).decode(String.self, at: "token") }
        #expect(codes == ["111111", "222222", "123456"])
        #expect(responder.asked.map(\.previousAttempt) == [.none, .none, .rejected(.threepidAuthFailed), .rejected(.threepidAuthFailed)])
        #expect(sender.requests(.requestTokenToRegisterMSISDN).count == 1)
        let lastRegistration = try #require(sender.requests(.register).last)
        let auth = try #require(try Self.json(lastRegistration)["auth"])
        #expect(try auth.decode(String.self, at: "type") == "m.login.msisdn")
    }

    /// Resend Code asks for another text for the same session: the same client secret with the next `send_attempt`,
    /// and the code then goes with the session ID of the newest answer.
    @Test func registrationPhoneStageResendSendsTheNextAttemptWithTheSameSecret() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: try UIASessionID("uia-phone"), flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-1", submitUrl: "https://example.org/submit")))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-2", submitUrl: "https://example.org/submit")))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")), .resendPhoneCode, .phoneCode(try ValidationCode("123456")),
        ])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        _ = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)

        // Assert
        let requests = try sender.requests(.requestTokenToRegisterMSISDN).map(Self.json)
        #expect(requests.count == 2)
        #expect(try requests.map { try $0.decode(Int64.self, at: "send_attempt") } == [1, 2])
        #expect(try requests[1].decode(String.self, at: "client_secret") == (try requests[0].decode(String.self, at: "client_secret")))
        #expect(try requests[1].decode(String.self, at: "phone_number") == "07700900123")
        let submission = try #require(sender.requests(.submitValidationToken).first)
        #expect(try Self.json(submission).decode(String.self, at: "sid") == "sid-2")
    }

    /// A number another account holds (`M_THREEPID_IN_USE`) does not end the registration (DESIGN 3.22.12): the phone
    /// stage asks for a number again with the refusal attached, never opens the browser page, and the next number gets
    /// its text and completes the stage with its code.
    @Test func registrationPhoneNumberTheServerRefusesIsAskedAgain() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: try UIASessionID("uia-phone"), flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(.requestTokenToRegisterMSISDN, .failure(.rejected(.threepidInUse, status: 400)))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-2", submitUrl: "https://example.org/submit")))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")),
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900456")), .phoneCode(try ValidationCode("123456")),
        ])
        let browser = await ScriptedBrowser { _, _ in .success(.dismissed) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let signedIn = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)

        // Assert
        let presented = await browser.presented
        #expect(presented.isEmpty)
        #expect(responder.asked.map(\.step).prefix(2) == [.collectPhoneNumber, .collectPhoneNumber])
        #expect(responder.asked.map(\.previousAttempt).prefix(2) == [.none, .rejected(.threepidInUse)])
        let numbers = try sender.requests(.requestTokenToRegisterMSISDN).map { try Self.json($0).decode(String.self, at: "phone_number") }
        #expect(numbers == ["07700900123", "07700900456"])
        let last = try Self.json(try #require(sender.requests(.register).last))
        #expect(try last["auth"]?.decode(String.self, at: "type") == "m.login.msisdn")
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
    }

    /// A `submit_url` that names a host outside the homeserver, its declared identity server and its issuer, plain
    /// `http` to a homeserver served over `https`, or a malformed one, is never sent a code: the phone stage moves to its
    /// fallback page at once, without asking for a code, and the registration completes there.
    @Test(arguments: [
        "https://id.attacker.example/_matrix/identity/v2/validate/msisdn/submitToken",
        "http://example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token", "/relative/submit_token",
    ])
    func registrationPhoneCodeIsNeverSentOutsideTheServersHosts(submitURL: String) async throws {
        // Arrange
        let sender = ScriptedSender()
        let challenge = UIAChallenge(session: try UIASessionID("uia-phone"), flows: [UIAFlow(stages: [.msisdn])])
        sender.script(.register, .failure(.interactiveAuthRequired(challenge)))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-1", submitUrl: submitURL)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [.phoneNumber(try PhoneNumber(country: "GB", number: "07700900123"))])
        let browser = await ScriptedBrowser { _, _ in .success(.dismissed) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let signedIn = try await flows.register(username: "bob", password: Self.registrationPassword, on: Self.hosts, responder: responder)

        // Assert
        let presented = await browser.presented
        #expect(presented.map(\.url.absoluteString) == ["https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=uia-phone"])
        #expect(sender.requests(.submitValidationToken).isEmpty)
        #expect(responder.asked.map(\.step) == [.collectPhoneNumber])
        let last = try Self.json(try #require(sender.requests(.register).last))
        #expect(try last["auth"]?.value() as JSONValue? == ["session": "uia-phone"])
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
    }

    /// A `submit_url` on the identity server the homeserver's `.well-known` declares is admitted: the code goes there
    /// as exactly `{sid, client_secret, token}`, the token as typed with its spaces, without an access token.
    @Test func registrationPhoneCodeGoesToAnAdmittedHostExactlyAsTyped() async throws {
        // Arrange
        let sender = ScriptedSender()
        let submitURL = "https://id.example.org/_matrix/identity/v2/validate/msisdn/submitToken"
        let hosts = ValidationHosts(homeserver: Self.homeserver, identityServer: try IdentityServerURL(validating: "https://id.example.org"), issuer: nil)
        let challenge = UIAChallenge(session: try UIASessionID("uia-phone"), flows: [UIAFlow(stages: [.msisdn])])
        sender.script(.register, .failure(.interactiveAuthRequired(challenge)))
        sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-7", submitUrl: submitURL)))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")), .phoneCode(try ValidationCode(" 12 34 ")),
        ])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        _ = try await flows.register(username: "bob", password: Self.registrationPassword, on: hosts, responder: responder)

        // Assert
        let secret = try Self.json(try #require(sender.requests(.requestTokenToRegisterMSISDN).first)).decode(String.self, at: "client_secret")
        let submissions = sender.requests(.submitValidationToken)
        #expect(submissions.map(\.location) == [.absolute(try EndpointURL(submitURL))])
        #expect(submissions.map(\.scope) == [.anonymous(Self.homeserver)])
        let body = try #require(submissions.first?.body)
        #expect(String(decoding: body, as: UTF8.self) == #"{"sid":"sid-7","client_secret":"\#(secret)","token":" 12 34 "}"#)
    }

    /// Plain `http` is admitted only to the local insecure homeserver's own host and port: its own address takes the
    /// code, while the same host on another port and another local host open the fallback page with nothing sent.
    @Test func registrationPhoneCodeOverPlainHttpGoesOnlyToTheLocalHomeserverItself() async throws {
        // Arrange
        let local = try HomeserverURL(validating: "http://127.0.0.1:8008")
        let hosts = ValidationHosts(homeserver: local, identityServer: nil, issuer: nil)
        let addresses = [
            "http://127.0.0.1:8008/_matrix/client/unstable/add_threepid/msisdn/submit_token",
            "http://127.0.0.1:8009/_matrix/client/unstable/add_threepid/msisdn/submit_token",
            "http://localhost:8008/_matrix/client/unstable/add_threepid/msisdn/submit_token",
        ]
        var senders: [ScriptedSender] = []
        var browsers: [ScriptedBrowser] = []
        for address in addresses {
            let sender = ScriptedSender()
            let challenge = UIAChallenge(session: try UIASessionID("uia-phone"), flows: [UIAFlow(stages: [.msisdn])])
            sender.script(.register, .failure(.interactiveAuthRequired(challenge)))
            sender.script(.requestTokenToRegisterMSISDN, .value(RequestTokenResponse(sid: "sid-1", submitUrl: address)))
            sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
            sender.script(
                .register,
                .value(RegisterResponse(userId: try UserId("@bob:localhost"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
            senders.append(sender)
            browsers.append(await ScriptedBrowser { _, _ in .success(.dismissed) })
        }

        // Act
        for (sender, browser) in zip(senders, browsers) {
            let responder = ScriptedResponder(answers: [
                .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")), .phoneCode(try ValidationCode("123456")),
            ])
            _ = try await Self.flows(sender: sender, browser: browser).register(
                username: "bob", password: Self.registrationPassword, on: hosts, responder: responder)
        }

        // Assert
        let sent = senders.map { $0.requests(.submitValidationToken).map(\.location) }
        #expect(sent == [[.absolute(try EndpointURL(addresses[0]))], [], []])
        var pages: [[String]] = []
        for browser in browsers {
            pages.append(await browser.presented.map(\.url.absoluteString))
        }
        let fallback = "http://127.0.0.1:8008/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=uia-phone"
        #expect(pages == [[], [fallback], [fallback]])
    }

    /// The registration's code submission checks the host again immediately before it sends: a validation whose
    /// `submit_url` the hosts do not admit (one that reached the submission without the token answer's check) sends
    /// nothing and is the typed `untrustedSubmitURL`, while an admitted one is sent.
    @Test func registrationCodeSubmissionChecksTheHostAgainBeforeSending() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        let tokens = RegistrationPhoneTokens(sender: sender, hosts: Self.hosts, options: SendOptions(trace: .random()))
        let outside = try EndpointURL("https://id.attacker.example/submit")
        let inside = try EndpointURL("https://example.org/submit")
        let code = try ValidationCode("123456")

        // Act
        let refused = try await tokens.submitCode(code, for: ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: outside))
        let refusedRequests = sender.requests(.submitValidationToken).count
        let accepted = try await tokens.submitCode(code, for: ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: inside))

        // Assert
        #expect(refused == .untrustedSubmitURL(outside))
        #expect(refusedRequests == 0)
        #expect(accepted == .validated)
        #expect(sender.requests(.submitValidationToken).map(\.location) == [.absolute(inside)])
    }

    /// The guest upgrade has no phone token request of its own: its phone stage opens the fallback page at once,
    /// asks for no number and posts no code anywhere, so no host ever receives one from it.
    @Test func guestUpgradePhoneStageOpensTheFallbackPageAndPostsNoCode() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: try UIASessionID("uia-guest"), flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@guest1:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("GUESTDEV"))))
        let responder = ScriptedResponder(answers: [])
        let browser = await ScriptedBrowser { _, _ in .success(.dismissed) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let answer = await flows.upgradeGuest(
            token: AccessToken("guest-token"), user: try UserId("@guest1:example.org"), device: try DeviceId("GUESTDEV"),
            password: Passphrase("Guest-secret-1"), on: Self.homeserver, responder: responder)

        // Assert
        let presented = await browser.presented
        #expect(presented.map(\.url.absoluteString) == ["https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=uia-guest"])
        #expect(responder.asked.isEmpty)
        #expect(sender.requests(.requestTokenToRegisterMSISDN).isEmpty)
        #expect(sender.requests(.submitValidationToken).isEmpty)
        guard case .answered(let session) = answer else {
            Issue.record("the upgrade did not complete through the fallback page: \(answer)")
            return
        }
        #expect(session.userId == (try UserId("@guest1:example.org")))
    }

    /// Generating a login token has no phone token request of its own, so its phone stage opens the fallback page at
    /// once, without asking for a number.
    @Test func loginTokenPhoneStageOpensTheFallbackPageWithoutAskingForANumber() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .generateLoginToken,
            .failure(.interactiveAuthRequired(UIAChallenge(session: try UIASessionID("uia-token"), flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(.generateLoginToken, .value(GenerateLoginTokenResponse(loginToken: "login-1", expiresInMs: 120_000)))
        let responder = ScriptedResponder(answers: [])
        let browser = await ScriptedBrowser { _, _ in .success(.dismissed) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let generated = try await flows.generateLoginToken(
            for: try AccountKey("0123456789abcdef0123456789abcdef"), on: Self.homeserver, user: .user("@bob:example.org"),
            responder: responder)

        // Assert
        let presented = await browser.presented
        #expect(presented.map(\.url.absoluteString) == ["https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=uia-token"])
        #expect(responder.asked.isEmpty)
        #expect(sender.requests(.requestTokenToRegisterMSISDN).isEmpty)
        #expect(generated.loginToken == "login-1")
    }

    /// The JSON body of `request`.
    private static func json(_ request: SentRequest) throws -> JSONView {
        try JSONDocument.parse(try #require(request.body)).root
    }

    /// A `POST /login` answer for `device` with refresh token `refresh-1` and a 120 s lifetime.
    private static func renewableLogin(device: String) -> ScriptedAnswer {
        .value(
            LoginResponse(
                userId: try! UserId("@alice:example.org"), accessToken: AccessToken("access-1"), refreshToken: RefreshToken("refresh-1"),
                expiresInMs: 120_000, deviceId: try! DeviceId(device)))
    }

    /// The own `/keys/query` answer listing `account`'s device with `keys`, as the continuity check expects it.
    private static func ownKeys(of account: RegisteredAccount, _ keys: DeviceIdentityKeys) throws -> QueryKeysResponse {
        let user = account.userId.rawValue
        let device = account.deviceId.rawValue
        let text = [
            #"{"device_keys":{"\#(user)":{"\#(device)":{"user_id":"\#(user)","device_id":"\#(device)","#,
            #""algorithms":["m.olm.v1.curve25519-aes-sha2"],"#,
            #""keys":{"ed25519:\#(device)":"\#(keys.ed25519)","curve25519:\#(device)":"\#(keys.curve25519)"},"signatures":{}}}}}"#,
        ].joined()
        return try QueryKeysResponse(json: try JSONDocument.parse(Array(text.utf8)).root)
    }

    /// The answer to an SSO `POST /login`.
    private static let ssoLogin = ScriptedAnswer.value(
        LoginResponse(userId: try! UserId("@alice:example.org"), accessToken: AccessToken("access-1"), deviceId: try! DeviceId("SSODEVICE")))

    /// The callback the server sends for the SSO redirect `request` opened: its `redirectUrl`, attempt included, with
    /// `loginToken` added.
    nonisolated private static func ssoCallback(answering request: WebAuthRequest, token: String) -> URL {
        var callback = URLComponents(string: ScriptedBrowser.query("redirectUrl", of: request.url) ?? "")
        let items = callback?.queryItems ?? []
        callback?.queryItems = items + [URLQueryItem(name: "loginToken", value: token)]
        return callback?.url ?? URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback")!
    }

    /// The callback of the authorisation `request` opened, with its own `state` and the code `code-<index>`; records
    /// the device of its scope in `device` for `whoami`.
    nonisolated private static func codeCallback(
        answering request: WebAuthRequest, index: Int, device: LastDevice
    ) -> Result<WebAuthResult, WebAuthFailure> {
        let state = ScriptedBrowser.query("state", of: request.url) ?? ""
        device.record(ScriptedBrowser.query("scope", of: request.url)?.components(separatedBy: "device:").last)
        return .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?state=\(state)&code=code-\(index)")!))
    }

    /// A `whoami` answer naming the device the last authorisation asked for.
    private static func owner(of device: LastDevice) -> ScriptedAnswer {
        .computed {
            .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: device.current))
        }
    }

    /// The executor under test.
    private static func flows(sender: ScriptedSender, browser: ScriptedBrowser, time: ManualTimeSource = ManualTimeSource()) async -> SignInFlows {
        SignInFlows(
            sender: sender, authenticator: browser, channel: .tests, estimate: ServerClockEstimate(time: time.timeSource),
            time: time.timeSource)
    }

    /// The homeserver of the tests.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")
    /// The hosts a validation code may go to on `homeserver`, which declares no identity server and delegates to no
    /// authorisation server: `example.org` alone.
    private static let hosts = ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil)
    /// A password the strength rule accepts, which every registration scenario registers with.
    private static let registrationPassword = try! StrongPassword("Bob-secret-1")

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

/// A legacy `POST /login` sign-in path (EI 1.9).
enum LegacyLogin: CaseIterable, Sendable {
    /// `m.login.password`.
    case password
    /// `m.login.token` with a token generated on another device (`POST /login/get_token`).
    case loginToken
    /// `m.login.token` with the login token of a single sign-on callback.
    case singleSignOn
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

/// The device the last authorisation a scripted browser presented asked for, so `whoami` can confirm it.
final class LastDevice: Sendable {
    /// The device ID text of the last scope seen.
    private let device = Mutex<String?>(nil)

    /// Nothing seen yet.
    init() {}

    /// The device of the last scope, when it is a valid device ID.
    var current: DeviceId? {
        device.withLock { $0 }.flatMap { try? DeviceId($0) }
    }

    /// Records the device ID text of a scope.
    func record(_ text: String?) {
        device.withLock { $0 = text }
    }
}
