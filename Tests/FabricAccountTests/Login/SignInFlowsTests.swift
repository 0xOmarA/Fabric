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
        #expect(responder.asked.map(\.step) == [.collectRegistrationToken, .acceptTerms(try TermsFixtures.validPolicies())])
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
            _ = try await flows.register(username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)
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
            username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)
        let stopped = await Self.failure { () async throws(SignInFailure) in
            _ = try await Self.flows(sender: refusing, browser: browser).register(
                username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)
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
        let responder = ScriptedResponder(answers: [.phoneNumber(number), .phoneCode("123456")])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        let signedIn = try await flows.register(username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)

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

    /// A wrong code (`success: false` from a server before v1.18, `M_TOKEN_INCORRECT` from a later one) asks for the
    /// code again with the refusal shown and keeps the session; the right code then completes the stage.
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
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")), .phoneCode("111111"), .phoneCode("222222"), .phoneCode("123456"),
        ])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        _ = try await flows.register(username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)

        // Assert
        let codes = try sender.requests(.submitValidationToken).map { try Self.json($0).decode(String.self, at: "token") }
        #expect(codes == ["111111", "222222", "123456"])
        #expect(responder.asked.map(\.previousAttempt) == [.none, .none, .rejected(.forbidden), .rejected(incorrect)])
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
            .phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")), .resendPhoneCode, .phoneCode("123456"),
        ])
        let flows = await Self.flows(sender: sender, browser: ScriptedBrowser { _, _ in .failure(.presentationUnavailable) })

        // Act
        _ = try await flows.register(username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)

        // Assert
        let requests = try sender.requests(.requestTokenToRegisterMSISDN).map(Self.json)
        #expect(requests.count == 2)
        #expect(try requests.map { try $0.decode(Int64.self, at: "send_attempt") } == [1, 2])
        #expect(try requests[1].decode(String.self, at: "client_secret") == (try requests[0].decode(String.self, at: "client_secret")))
        #expect(try requests[1].decode(String.self, at: "phone_number") == "07700900123")
        let submission = try #require(sender.requests(.submitValidationToken).first)
        #expect(try Self.json(submission).decode(String.self, at: "sid") == "sid-2")
    }

    /// A server that refuses to text the number (`M_THREEPID_DENIED`) does not end the registration: the phone stage
    /// opens its fallback page in the browser sheet and, once the sheet closes, the request goes again with the
    /// session alone.
    @Test func registrationPhoneStageDeniedByServerFallsBackToTheBrowserPage() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .register,
            .failure(.interactiveAuthRequired(UIAChallenge(session: try UIASessionID("uia-phone"), flows: [UIAFlow(stages: [.msisdn])]))))
        sender.script(.requestTokenToRegisterMSISDN, .failure(.rejected(.threepidDenied, status: 403)))
        sender.script(
            .register,
            .value(RegisterResponse(userId: try UserId("@bob:example.org"), accessToken: AccessToken("access-1"), deviceId: try DeviceId("BOBDEVICE"))))
        let responder = ScriptedResponder(answers: [.phoneNumber(try PhoneNumber(country: "GB", number: "07700900123"))])
        let browser = await ScriptedBrowser { _, _ in .success(.dismissed) }
        let flows = await Self.flows(sender: sender, browser: browser)

        // Act
        let signedIn = try await flows.register(username: "bob", password: Passphrase("secret"), on: Self.homeserver, responder: responder)

        // Assert
        let presented = await browser.presented
        #expect(presented.map(\.url.absoluteString) == ["https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=uia-phone"])
        #expect(presented.first?.completion == .userDismissal)
        let last = try Self.json(try #require(sender.requests(.register).last))
        #expect(try last["auth"]?.value() == ["session": "uia-phone"])
        #expect(sender.requests(.submitValidationToken).isEmpty)
        #expect(signedIn.userId == (try UserId("@bob:example.org")))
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
