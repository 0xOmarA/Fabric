import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The UIA engine as a pure state machine (EI 1.9; C67, A10). Weaker oracle: the challenges are written from
/// the specification's UIA section; the engine's behaviour against tuwunel's registration UIA is covered by
/// the integration suite.
struct UIAExchangeTests {
    /// A registration challenge whose only flow is registration token, terms and dummy asks for the token first,
    /// submits it with the session, then asks for the terms.
    @Test func registrationFlowAsksForTokenThenTermsWithTheSession() throws {
        // Arrange
        let session = try UIASessionID("session-1")
        var exchange = UIAExchange(context: try Self.context())
        let params = try TermsFixtures.validParams()
        let first = UIAChallenge(session: session, flows: [UIAFlow(stages: [.registrationToken, .terms, .dummy])], params: params)
        let second = UIAChallenge(
            session: session, flows: [UIAFlow(stages: [.registrationToken, .terms, .dummy])], completed: [.registrationToken], params: params)
        let terms = UIAStageRequest(session: session, step: .acceptTerms(try TermsFixtures.validPolicies()), previousAttempt: .none)

        // Act
        let asked = exchange.receive(first)
        let submitted = exchange.answer(.registrationToken("token-1"))
        let next = exchange.receive(second)

        // Assert
        #expect(asked == .ask(UIAStageRequest(session: session, step: .collectRegistrationToken, previousAttempt: .none)))
        #expect(submitted == .submit(UIAAuthData(session: session, stage: .registrationToken("token-1"))))
        #expect(next == .ask(terms))
        #expect(exchange.state == .awaitingStage(terms))
    }

    /// A wrong password re-prompts in `awaitingStage` with the rejection attached instead of abandoning (C67).
    @Test func wrongPasswordAsksAgainWithTheRejection() throws {
        // Arrange
        let session = try UIASessionID("session-2")
        var exchange = UIAExchange(context: try Self.context())
        _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.password])]))
        _ = exchange.answer(.password(Passphrase("wrong")))

        // Act
        let action = exchange.receive(
            UIAChallenge(session: session, flows: [UIAFlow(stages: [.password])], stageError: .rejected(.forbidden)))

        // Assert
        let expected = UIAStageRequest(session: session, step: .collectPassword(.user("@alice:example.org")), previousAttempt: .rejected(.forbidden))
        #expect(action == .ask(expected))
        #expect(exchange.state == .awaitingStage(expected))
    }

    /// A browser stage opens the fallback page, and closing it resubmits with the session alone.
    @Test func fallbackStageResubmitsWithTheSessionOnlyAfterTheSheetCloses() throws {
        // Arrange
        let session = try UIASessionID("session-3")
        var exchange = UIAExchange(context: try Self.context())

        // Act
        let opened = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.unknown("org.example.captcha")])]))
        let resubmitted = exchange.browserClosed()

        // Assert
        guard case .openBrowser(let url, .fallback(.unknown("org.example.captcha"))) = opened else {
            Issue.record("expected the fallback page, got \(opened)")
            return
        }
        #expect(url.absoluteString == "https://example.org/_matrix/client/v3/auth/org.example.captcha/fallback/web?session=session-3")
        #expect(resubmitted == .submit(UIAAuthData(session: session, stage: .sessionOnly)))
        #expect(exchange.state == .submitting(.sessionOnly))
    }

    /// A server that asks again for the dummy stage it was just sent, with nothing more completed, stops the
    /// exchange instead of looping.
    @Test func repeatedDummyWithoutProgressStops() throws {
        // Arrange
        let session = try UIASessionID("session-4")
        var exchange = UIAExchange(context: try Self.context())
        let challenge = UIAChallenge(session: session, flows: [UIAFlow(stages: [.dummy])])
        let first = exchange.receive(challenge)

        // Act
        let second = exchange.receive(challenge)

        // Assert
        #expect(first == .submit(UIAAuthData(session: session, stage: .dummy)))
        #expect(second == .stop(.noProgress(.dummy)))
        #expect(exchange.state == .abandoned(.noProgress(.dummy)))
    }

    /// A challenge whose every flow needs a stage the exchange is told it cannot complete abandons with the flows.
    @Test func onlyUnsupportedFlowsAbandonWithThem() throws {
        // Arrange
        let flows = [UIAFlow(stages: [.unknown("org.example.captcha")])]
        var exchange = UIAExchange(context: try Self.context(), supported: SupportedAuthStages(types: [.password], unknownStages: .unsupported))

        // Act
        let action = exchange.receive(UIAChallenge(session: try UIASessionID("session-5"), flows: flows))

        // Assert
        #expect(action == .stop(.unsupported(flows)))
        #expect(exchange.state == .abandoned(.unsupported(flows)))
    }

    /// Terms whose policy has no version stop the exchange with the typed problem: the user is never asked, nothing
    /// is submitted, and an acceptance arriving afterwards submits nothing either.
    @Test func invalidTermsAbandonsWithoutAsking() throws {
        // Arrange
        let session = try UIASessionID("session-8")
        var exchange = UIAExchange(context: try Self.context())
        let challenge = UIAChallenge(
            session: session, flows: [UIAFlow(stages: [.terms, .dummy])], params: try TermsFixtures.versionlessParams())

        // Act
        let action = exchange.receive(challenge)
        let late = exchange.answer(.acceptedTerms)

        // Assert
        #expect(action == .stop(.invalidParameters(TermsFixtures.versionlessProblem)))
        #expect(late == .stop(.cancelledByUser))
        #expect(exchange.state == .abandoned(.cancelledByUser))
    }

    /// The email stage asks for an address, requests a token for it, asks the user to follow the link, then
    /// submits the validation's credentials.
    @Test func emailStageRequestsTokenThenSubmitsTheValidation() throws {
        // Arrange
        let session = try UIASessionID("session-6")
        var exchange = UIAExchange(context: try Self.context())
        _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.emailIdentity])]))

        // Act
        let request = exchange.answer(.emailAddress("alice@example.org"))
        let waiting = exchange.emailValidationStarted(ThreePidValidation(sid: "sid-1", clientSecret: "secret1", submitURL: nil))
        let submitted = exchange.answer(.emailConfirmed)

        // Assert
        #expect(request == .requestEmailToken(address: "alice@example.org"))
        #expect(
            waiting
                == .ask(
                    UIAStageRequest(
                        session: session, step: .awaitEmailValidation(ThreePidValidation(sid: "sid-1", clientSecret: "secret1", submitURL: nil)),
                        previousAttempt: .none)))
        #expect(submitted == .submit(UIAAuthData(session: session, stage: .emailIdentity(ThreePidCredentials(sid: "sid-1", clientSecret: "secret1")))))
    }

    /// The phone stage asks for a number, requests a token for it, asks for the code of the text, posts the code to
    /// the `submit_url` with the validation's session and secret, and once the code is accepted submits
    /// `m.login.msisdn` with `threepid_creds` of the same session ID and client secret.
    @Test func msisdnStageRequestsTokenThenSubmitsThreepidCreds() throws {
        // Arrange
        let session = try UIASessionID("session-8")
        var exchange = UIAExchange(context: try Self.context().with(phone: .native))
        let number = try PhoneNumber(country: "GB", number: "07700900123")
        let url = try EndpointURL("https://example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token")
        let session8 = ThreePidValidation(sid: "sid-8", clientSecret: "secret8", submitURL: url)
        let validation = PhoneValidation(number: number, session: session8, sendAttempt: 1)
        let code = try ValidationCode("123456")

        // Act
        let asked = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))
        let request = exchange.answer(.phoneNumber(number))
        let waiting = exchange.phoneTokenRequested(.sent(validation))
        let posting = exchange.answer(.phoneCode(code))
        let submitted = exchange.phoneCodeChecked(.validated)

        // Assert
        #expect(asked == .ask(UIAStageRequest(session: session, step: .collectPhoneNumber, previousAttempt: .none)))
        #expect(request == .requestPhoneToken(.first(number)))
        #expect(waiting == .ask(UIAStageRequest(session: session, step: .awaitPhoneValidation(validation), previousAttempt: .none)))
        #expect(validation.code == .submitURL)
        #expect(posting == .submitPhoneCode(code, session8))
        #expect(submitted == .submit(UIAAuthData(session: session, stage: .msisdn(ThreePidCredentials(sid: "sid-8", clientSecret: "secret8")))))
        #expect(exchange.state == .submitting(.stage(.msisdn)))
    }

    /// Without a `submit_url` the server validates the number on its own: the user's confirmation submits the stage
    /// at once, a typed code does not fit and asks again, and Resend asks for the same validation's text again.
    @Test func msisdnStageWithoutSubmitURLSubmitsOnConfirmation() throws {
        // Arrange
        let session = try UIASessionID("session-9")
        var exchange = UIAExchange(context: try Self.context().with(phone: .native))
        let validation = PhoneValidation(
            number: try PhoneNumber(country: "US", number: "2025550123"),
            session: ThreePidValidation(sid: "sid-9", clientSecret: "secret9", submitURL: nil), sendAttempt: 1)
        _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))
        _ = exchange.answer(.phoneNumber(validation.number))
        let waiting = exchange.phoneTokenRequested(.sent(validation))

        // Act
        let typedCode = exchange.answer(.phoneCode(try ValidationCode("123456")))
        let resend = exchange.answer(.resendPhoneCode)
        let confirmed = exchange.answer(.phoneConfirmed)

        // Assert
        #expect(validation.code == .serverValidates)
        #expect(typedCode == waiting)
        #expect(resend == .requestPhoneToken(.resend(validation)))
        #expect(confirmed == .submit(UIAAuthData(session: session, stage: .msisdn(ThreePidCredentials(sid: "sid-9", clientSecret: "secret9")))))
    }

    /// A code the `submit_url` refuses asks for the code again with `M_THREEPID_AUTH_FAILED` attached, keeping the
    /// validation.
    @Test func wrongPhoneCodeAsksAgainWithTheRefusal() throws {
        // Arrange
        let session = try UIASessionID("session-10")
        var exchange = UIAExchange(context: try Self.context().with(phone: .native))
        let validation = try Self.codeValidation(sid: "sid-10")
        _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))
        _ = exchange.answer(.phoneNumber(validation.number))
        _ = exchange.phoneTokenRequested(.sent(validation))
        _ = exchange.answer(.phoneCode(try ValidationCode("000000")))

        // Act
        let again = exchange.phoneCodeChecked(.wrongCode)

        // Assert
        let expected = UIAStageRequest(session: session, step: .awaitPhoneValidation(validation), previousAttempt: .rejected(.threepidAuthFailed))
        #expect(again == .ask(expected))
        #expect(exchange.state == .awaitingStage(expected))
    }

    /// The other typed outcomes of a code submission: too many attempts asks for the code again with
    /// `M_LIMIT_EXCEEDED` attached; an ended validation session asks for a number again, whose answer requests a first
    /// text with a fresh secret; a `submit_url` the send-time host check refused moves the stage to its fallback page.
    @Test func phoneCodeOutcomesAskAgainRestartOrFallBack() throws {
        // Arrange
        let session = try UIASessionID("session-14")
        let validation = try Self.codeValidation(sid: "sid-14")
        let other = try PhoneNumber(country: "GB", number: "07700900456")
        var exchanges: [UIAExchange] = []
        for _ in 0..<3 {
            var exchange = UIAExchange(context: try Self.context().with(phone: .native))
            _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))
            _ = exchange.answer(.phoneNumber(validation.number))
            _ = exchange.phoneTokenRequested(.sent(validation))
            _ = exchange.answer(.phoneCode(try ValidationCode("000000")))
            exchanges.append(exchange)
        }
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=session-14"))
        let outside = try EndpointURL("https://id.attacker.example/submit")

        // Act
        let limited = exchanges[0].phoneCodeChecked(.tooManyAttempts)
        let expired = exchanges[1].phoneCodeChecked(.sessionExpired)
        let restarted = exchanges[1].answer(.phoneNumber(other))
        let fellBack = exchanges[2].phoneCodeChecked(.untrustedSubmitURL(outside))

        // Assert
        let rateLimit = StageError.rejected(.limitExceeded(retryAfter: .notGiven))
        #expect(limited == .ask(UIAStageRequest(session: session, step: .awaitPhoneValidation(validation), previousAttempt: rateLimit)))
        #expect(expired == .ask(UIAStageRequest(session: session, step: .collectPhoneNumber, previousAttempt: .rejected(.threepidAuthFailed))))
        #expect(restarted == .requestPhoneToken(.first(other)))
        #expect(fellBack == .openBrowser(page, .fallback(.msisdn)))
    }

    /// A number the server refuses, held by another account (`M_THREEPID_IN_USE`) or not allowed
    /// (`M_THREEPID_DENIED`), asks for a number again with the refusal attached, on the first text and on Resend Code
    /// alike, and the next number goes out as a first text (DESIGN 3.22.12): the stage never moves to the browser page
    /// and the registration is not abandoned.
    @Test(arguments: [MatrixErrorKind.threepidInUse, .threepidDenied], [false, true])
    func refusedPhoneNumberIsAskedAgainWithTheRefusal(refusal: MatrixErrorKind, onResend: Bool) throws {
        // Arrange
        let session = try UIASessionID("session-13")
        var exchange = UIAExchange(context: try Self.context().with(phone: .native))
        let refused = try PhoneNumber(country: "GB", number: "07700900123")
        let other = try PhoneNumber(country: "GB", number: "07700900456")
        let validation = PhoneValidation(
            number: refused, session: ThreePidValidation(sid: "sid-13", clientSecret: "secret13", submitURL: try EndpointURL("https://example.org/submit")),
            sendAttempt: 1)
        _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))
        _ = exchange.answer(.phoneNumber(refused))
        if onResend {
            _ = exchange.phoneTokenRequested(.sent(validation))
            _ = exchange.answer(.resendPhoneCode)
        }

        // Act
        let again = exchange.phoneTokenRequested(.failed(.rejected(refusal, status: 400)))
        let next = exchange.answer(.phoneNumber(other))

        // Assert
        let expected = UIAStageRequest(session: session, step: .collectPhoneNumber, previousAttempt: .rejected(refusal))
        #expect(again == .ask(expected))
        #expect(next == .requestPhoneToken(.first(other)))
    }

    /// A server that refuses the medium, or names a `submit_url` Fabric does not post to, moves the phone stage to its
    /// fallback page instead of abandoning; any other failure of the token request abandons.
    @Test(arguments: [
        PhoneTokenOutcome.failed(.rejected(.threepidMediumNotSupported, status: 400)),
        PhoneTokenOutcome.unusableSubmitURL,
    ])
    func refusedPhoneTokenOpensTheFallbackPage(outcome: PhoneTokenOutcome) throws {
        // Arrange
        let session = try UIASessionID("session-11")
        var exchange = UIAExchange(context: try Self.context().with(phone: .native))
        _ = exchange.receive(UIAChallenge(session: session, flows: [UIAFlow(stages: [.msisdn])]))
        _ = exchange.answer(.phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")))
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=session-11"))

        // Act
        let opened = exchange.phoneTokenRequested(outcome)
        let resubmitted = exchange.browserClosed()

        // Assert
        #expect(opened == .openBrowser(page, .fallback(.msisdn)))
        #expect(resubmitted == .submit(UIAAuthData(session: session, stage: .sessionOnly)))
    }

    /// A token request that fails for another reason (the server is unreachable) abandons with that failure.
    @Test func failedPhoneTokenRequestAbandons() throws {
        // Arrange
        var exchange = UIAExchange(context: try Self.context().with(phone: .native))
        _ = exchange.receive(UIAChallenge(session: try UIASessionID("session-12"), flows: [UIAFlow(stages: [.msisdn])]))
        _ = exchange.answer(.phoneNumber(try PhoneNumber(country: "GB", number: "07700900123")))

        // Act
        let action = exchange.phoneTokenRequested(.failed(.serverUnavailable(status: 503)))

        // Assert
        #expect(action == .stop(.failed(.serverUnavailable(status: 503))))
    }

    /// A pending validation of a text to a GB number whose code goes to a `submit_url` on the homeserver.
    private static func codeValidation(sid: String) throws -> PhoneValidation {
        let session = ThreePidValidation(sid: sid, clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit"))
        return PhoneValidation(number: try PhoneNumber(country: "GB", number: "07700900123"), session: session, sendAttempt: 1)
    }

    /// Cancelling a stage abandons the exchange as cancelled.
    @Test func cancelledStageAbandonsTheExchange() throws {
        // Arrange
        var exchange = UIAExchange(context: try Self.context())
        _ = exchange.receive(UIAChallenge(session: try UIASessionID("session-7"), flows: [UIAFlow(stages: [.password])]))

        // Act
        let action = exchange.answer(.cancel)

        // Assert
        #expect(action == .stop(.cancelledByUser))
        #expect(exchange.state == .abandoned(.cancelledByUser))
    }

    /// Terms whose `policies` object is empty are submitted at once as `m.login.terms` with the session, without
    /// asking; a server that asks for them again with nothing more completed stops the exchange instead of a loop.
    @Test func emptyTermsAreSubmittedOnceWithoutAsking() throws {
        // Arrange
        let session = try UIASessionID("session-9")
        var exchange = UIAExchange(context: try Self.context())
        let challenge = UIAChallenge(session: session, flows: [UIAFlow(stages: [.terms])], params: try TermsFixtures.emptyParams())
        let first = exchange.receive(challenge)

        // Act
        let second = exchange.receive(challenge)

        // Assert
        guard case .submit(let auth) = first else {
            Issue.record("the empty terms were not submitted: \(first)")
            return
        }
        #expect(auth.jsonValue() == ["type": "m.login.terms", "session": "session-9"])
        #expect(second == .stop(.noProgress(.terms)))
        #expect(exchange.state == .abandoned(.noProgress(.terms)))
    }

    /// Terms without a `policies` key stay invalid: the exchange stops with the typed problem and submits nothing.
    @Test func termsWithoutAPoliciesKeyStopWithoutSubmitting() throws {
        // Arrange
        var exchange = UIAExchange(context: try Self.context())
        let challenge = UIAChallenge(
            session: try UIASessionID("session-10"), flows: [UIAFlow(stages: [.terms])], params: try TermsFixtures.policylessParams())

        // Act
        let action = exchange.receive(challenge)

        // Assert
        #expect(action == .stop(.invalidParameters(.terms(.policiesMissing))))
    }

    /// An `m.login.sso` stage opens its fallback page; once the browser closes the request goes again with an `auth`
    /// of the session alone, no `type`; a later challenge that still lists the stage opens the page again rather than
    /// resubmitting by itself.
    @Test func ssoStageResubmitsTheSessionOnlyAfterTheBrowserCloses() throws {
        // Arrange
        let session = try UIASessionID("ses")
        var exchange = UIAExchange(context: try Self.context())
        let challenge = UIAChallenge(session: session, flows: [UIAFlow(stages: [.sso])])
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=ses"))

        // Act
        let opened = exchange.receive(challenge)
        let resubmitted = exchange.browserClosed()
        let again = exchange.receive(challenge)

        // Assert
        guard case .submit(let auth) = resubmitted else {
            Issue.record("the closed page did not resubmit: \(resubmitted)")
            return
        }
        #expect(opened == .openBrowser(page, .fallback(.sso)))
        #expect(auth.jsonValue() == ["session": "ses"])
        #expect(again == .openBrowser(page, .fallback(.sso)))
    }

    /// A pending browser step takes the sheet's answers: Continue in Browser opens its page, Done resubmits with the
    /// session alone, and any other answer asks again.
    @Test func browserStepTakesContinueInBrowserAndDone() throws {
        // Arrange
        let session = try UIASessionID("session-11")
        let challenge = UIAChallenge(session: session, flows: [UIAFlow(stages: [.sso])])
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=session-11"))
        var opening = UIAExchange(context: try Self.context())
        var finishing = UIAExchange(context: try Self.context())
        var mistaken = UIAExchange(context: try Self.context())
        _ = opening.receive(challenge)
        _ = finishing.receive(challenge)
        _ = mistaken.receive(challenge)

        // Act
        let opened = opening.answer(.openBrowserPage)
        let finished = finishing.answer(.browserFinished)
        let askedAgain = mistaken.answer(.password(Passphrase("hunter2")))

        // Assert
        #expect(opened == .openBrowser(page, .fallback(.sso)))
        #expect(finished == .submit(UIAAuthData(session: session, stage: .sessionOnly)))
        #expect(askedAgain == .ask(UIAStageRequest(session: session, step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none)))
    }

    /// The context of the tests: alice on example.org.
    private static func context() throws -> UIAContext {
        UIAContext(homeserver: try HomeserverURL(validating: "https://example.org"), user: .user("@alice:example.org"))
    }
}
