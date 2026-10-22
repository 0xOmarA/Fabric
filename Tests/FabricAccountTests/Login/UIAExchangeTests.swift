import FabricAPI
import FabricAccount
import FabricCore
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

    /// A challenge whose every flow needs MSISDN, which Fabric does not implement, abandons with the flows.
    @Test func onlyUnsupportedFlowsAbandonWithThem() throws {
        // Arrange
        let flows = [UIAFlow(stages: [.msisdn])]
        var exchange = UIAExchange(context: try Self.context())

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
        let waiting = exchange.emailValidationStarted(ThreePidValidation(sid: "sid-1", clientSecret: "secret1"))
        let submitted = exchange.answer(.emailConfirmed)

        // Assert
        #expect(request == .requestEmailToken(address: "alice@example.org"))
        #expect(
            waiting
                == .ask(
                    UIAStageRequest(
                        session: session, step: .awaitEmailValidation(ThreePidValidation(sid: "sid-1", clientSecret: "secret1")),
                        previousAttempt: .none)))
        #expect(submitted == .submit(UIAAuthData(session: session, stage: .emailIdentity(ThreePidCredentials(sid: "sid-1", clientSecret: "secret1")))))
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

    /// The context of the tests: alice on example.org.
    private static func context() throws -> UIAContext {
        UIAContext(homeserver: try HomeserverURL(validating: "https://example.org"), user: .user("@alice:example.org"))
    }
}
