import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The choice of a user-interactive authentication flow and the objects that answer it.
struct UIAPlannerTests {
    /// The homeserver the fallback pages belong to.
    private static func homeserver() throws -> HomeserverURL {
        try HomeserverURL(validating: "https://matrix.example.org")
    }

    /// A URL from text known to be valid.
    private static func url(_ text: String) throws -> URL {
        try #require(URL(string: text))
    }

    /// The planner skips flows with a stage it is told it cannot complete, prefers the first flow that
    /// keeps the stages already completed, completes unknown stages through the fallback page and answers
    /// the first remaining stage of the chosen flow.
    @Test func uiaPlannerChoosesSupportedFlow() throws {
        // Arrange
        let user = UserIdentifier.user("@alice:example.org")
        let context = UIAContext(homeserver: try Self.homeserver(), user: user)
        let passwordAndDummy = SupportedAuthStages(types: [.password, .dummy], unknownStages: .unsupported)
        let skipsUnsupported = try Self.challenge(
            "{\"session\":\"s1\",\"flows\":[{\"stages\":[\"org.example.captcha\",\"m.login.dummy\"]},{\"stages\":[\"m.login.password\"]}]}")
        let continues = try Self.challenge(
            "{\"session\":\"s2\",\"completed\":[\"m.login.sso\"],\"flows\":[{\"stages\":[\"m.login.password\"]},{\"stages\":[\"m.login.sso\",\"m.login.dummy\"]}]}")
        let unknown = try Self.challenge("{\"session\":\"abc def\",\"flows\":[{\"stages\":[\"org.example.captcha\"]}]}")
        let unsupported = try Self.challenge("{\"session\":\"s3\",\"flows\":[{\"stages\":[\"org.example.captcha\"]}]}")
        let terms = try Self.challenge(
            """
            {"session":"s4","completed":["m.login.registration_token"],"flows":[{"stages":["m.login.registration_token","m.login.terms","m.login.dummy"]}],
             "params":{"m.login.terms":{"policies":{"privacy_policy":{"version":"1.2","en":{"name":"Privacy Policy","url":"https://example.org/privacy-1.2-en.html"},"fr":{"name":"Politique","url":"https://example.org/privacy-1.2-fr.html"}}}}}}
            """)

        // Act
        let first = UIAPlanner.next(for: skipsUnsupported, supported: passwordAndDummy, context: context)
        let second = UIAPlanner.next(for: continues, supported: .fabric, context: context)
        let third = UIAPlanner.next(for: unknown, supported: .fabric, context: context)
        let fourth = UIAPlanner.next(for: unsupported, supported: passwordAndDummy, context: context)
        let fifth = UIAPlanner.next(for: terms, supported: .fabric, context: context)

        // Assert
        #expect(first == .collectPassword(user))
        #expect(second == .submitDummy)
        #expect(
            third
                == .completeInBrowser(
                    try Self.url("https://matrix.example.org/_matrix/client/v3/auth/org.example.captcha/fallback/web?session=abc%20def"),
                    .fallback(.unknown("org.example.captcha"))))
        #expect(fourth == .unsupported(unsupported.flows))
        #expect(
            fifth
                == .acceptTerms([
                    try TermsPolicy(
                        id: "privacy_policy", version: "1.2",
                        translations: [
                            try TermsTranslation(language: "en", name: "Privacy Policy", url: "https://example.org/privacy-1.2-en.html"),
                            try TermsTranslation(language: "fr", name: "Politique", url: "https://example.org/privacy-1.2-fr.html"),
                        ])
                ]))
    }

    /// A flow that needs only a phone number is completed natively where the operation can request a phone token:
    /// the planner asks for the number, then, once a text went out, for its code.
    @Test func msisdnOnlyFlowAsksForAPhoneNumber() throws {
        // Arrange
        let challenge = try Self.challenge("{\"session\":\"S\",\"flows\":[{\"stages\":[\"m.login.msisdn\"]}]}")
        let base = UIAContext(homeserver: try Self.homeserver(), user: .user("alice"))
        let submitURL = try EndpointURL("https://matrix.example.org/_matrix/client/unstable/submit")
        let pending = PhoneValidation(
            number: try PhoneNumber(country: "GB", number: "07700900123"),
            session: ThreePidValidation(sid: "sid1", clientSecret: "secret", submitURL: submitURL), sendAttempt: 1)

        // Act
        let asking = UIAPlanner.next(for: challenge, supported: .fabric, context: base.with(phone: .native))
        let waiting = UIAPlanner.next(for: challenge, supported: .fabric, context: base.with(phone: .validating(pending)))

        // Assert
        #expect(asking == .collectPhoneNumber)
        #expect(waiting == .awaitPhoneValidation(pending))
    }

    /// An operation that cannot request a phone token (the default context) completes the phone stage in the
    /// spec fallback page of `m.login.msisdn` instead of giving up on the flow; without a session there is no
    /// page to open.
    @Test func msisdnWithoutAPhoneSourceUsesTheFallbackPage() throws {
        // Arrange
        let challenge = try Self.challenge("{\"session\":\"S\",\"flows\":[{\"stages\":[\"m.login.msisdn\"]}]}")
        let sessionless = try Self.challenge("{\"flows\":[{\"stages\":[\"m.login.msisdn\"]}]}")
        let context = UIAContext(homeserver: try Self.homeserver(), user: .user("alice"))

        // Act
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: context)
        let withoutSession = UIAPlanner.next(for: sessionless, supported: .fabric, context: context)

        // Assert
        #expect(
            step
                == .completeInBrowser(
                    try Self.url("https://matrix.example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=S"),
                    .fallback(.msisdn)))
        #expect(withoutSession == .unsupported(sessionless.flows))
    }

    /// Whatever the server lists first, a flow that contains the stages already completed is preferred over
    /// an earlier flow that does not, and the answer is that flow's next stage.
    @Test func plannerPrefersTheFlowThatExtendsCompletedStages() throws {
        // Arrange
        let context = UIAContext(homeserver: try Self.homeserver(), user: .user("alice"))
        let challenge = try Self.challenge(
            "{\"session\":\"s\",\"completed\":[\"m.login.recaptcha\"],\"flows\":[{\"stages\":[\"m.login.password\"]},{\"stages\":[\"m.login.recaptcha\",\"m.login.registration_token\"]}]}")

        // Act
        let step = UIAPlanner.next(for: challenge, supported: .fabric, context: context)
        let flow = UIAPlanner.chosenFlow(of: challenge, supported: .fabric)

        // Assert
        #expect(step == .collectRegistrationToken)
        #expect(flow?.stages == [.recaptcha, .registrationToken])
    }

    /// `m.oauth` opens the account-management URL of its parameters; without a URL, or a browser stage
    /// without a session, nothing can be completed.
    @Test func browserStagesNeedTheirUrlAndSession() throws {
        // Arrange
        let context = UIAContext(homeserver: try Self.homeserver(), user: .user("alice"))
        let oauth = try Self.challenge(
            "{\"session\":\"s\",\"flows\":[{\"stages\":[\"m.oauth\"]}],\"params\":{\"m.oauth\":{\"url\":\"https://account.example.org/reset?action=org.matrix.cross_signing_reset\"}}}")
        let oauthWithoutURL = try Self.challenge("{\"session\":\"s\",\"flows\":[{\"stages\":[\"m.oauth\"]}]}")
        let sessionless = try Self.challenge("{\"flows\":[{\"stages\":[\"m.login.recaptcha\"]}]}")

        // Act
        let opened = UIAPlanner.next(for: oauth, supported: .fabric, context: context)
        let missingURL = UIAPlanner.next(for: oauthWithoutURL, supported: .fabric, context: context)
        let missingSession = UIAPlanner.next(for: sessionless, supported: .fabric, context: context)

        // Assert
        #expect(
            opened
                == .completeInBrowser(
                    try Self.url("https://account.example.org/reset?action=org.matrix.cross_signing_reset"), .accountManagement))
        #expect(missingURL == .unsupported(oauthWithoutURL.flows))
        #expect(missingSession == .unsupported(sessionless.flows))
    }

    /// The email stage asks for an address until the executor has started a validation, then waits for
    /// the user's confirmation; the dummy stage needs no input.
    @Test func emailStageAsksThenAwaitsAndDummySubmitsAtOnce() throws {
        // Arrange
        let challenge = try Self.challenge("{\"session\":\"s\",\"flows\":[{\"stages\":[\"m.login.email.identity\"]}]}")
        let dummy = try Self.challenge("{\"session\":\"s\",\"flows\":[{\"stages\":[\"m.login.dummy\"]}]}")
        let user = UserIdentifier.user("alice")
        let pending = ThreePidValidation(sid: "sid1", clientSecret: "secret", submitURL: nil)

        // Act
        let asking = UIAPlanner.next(for: challenge, supported: .fabric, context: UIAContext(homeserver: try Self.homeserver(), user: user))
        let waiting = UIAPlanner.next(
            for: challenge, supported: .fabric, context: UIAContext(homeserver: try Self.homeserver(), user: user, pendingEmail: pending))
        let submitting = UIAPlanner.next(for: dummy, supported: .fabric, context: UIAContext(homeserver: try Self.homeserver(), user: user))

        // Assert
        #expect(asking == .collectEmailAddress)
        #expect(waiting == .awaitEmailValidation(pending))
        #expect(submitting == .submitDummy)
    }

    /// A 401 body reads into the session, flows, completed stages, parameters and the error of the last
    /// attempt, and encodes back to the members it had.
    @Test func challengeReadsSessionFlowsAndStageError() throws {
        // Arrange
        let text =
            "{\"session\":\"xxxxxxyz\",\"flows\":[{\"stages\":[\"m.login.password\"]}],\"completed\":[\"m.login.recaptcha\"],\"params\":{\"m.login.recaptcha\":{\"public_key\":\"6Le\"}},\"errcode\":\"M_FORBIDDEN\",\"error\":\"Invalid password\"}"

        // Act
        let challenge = try Self.challenge(text)

        // Assert
        #expect(challenge.session?.rawValue == "xxxxxxyz")
        #expect(challenge.flows == [UIAFlow(stages: [.password])])
        #expect(challenge.completed == [.recaptcha])
        #expect(challenge.params.recaptchaPublicKey == "6Le")
        #expect(challenge.stageError == .rejected(.forbidden))
        #expect(
            SpecFixtures.normalised(challenge.jsonValue())
                == SpecFixtures.normalised(try JSONDocument.parse(Array(text.utf8)).root.value()))
    }

    /// The `auth` object of a password answer carries the type, the session, the identifier and the
    /// password, and a session-only answer carries only the session.
    @Test func authDataEncodesPasswordAndSessionOnlyAnswers() throws {
        // Arrange
        let password = UIAAuthData(
            session: try UIASessionID("s1"),
            stage: .password(identifier: .user("@alice:example.org"), password: Passphrase("hunter2")))
        let sessionOnly = UIAAuthData(session: try UIASessionID("s1"), stage: .sessionOnly)

        // Act
        let first = String(decoding: password.jsonValue().encoded(), as: UTF8.self)
        let second = String(decoding: sessionOnly.jsonValue().encoded(), as: UTF8.self)
        let decoded = try UIAAuthData(json: try JSONDocument.parse(Array(first.utf8)).root)

        // Assert
        #expect(first == "{\"type\":\"m.login.password\",\"session\":\"s1\",\"identifier\":{\"type\":\"m.id.user\",\"user\":\"@alice:example.org\"},\"password\":\"hunter2\"}")
        #expect(second == "{\"session\":\"s1\"}")
        #expect(decoded == password)
    }

    /// An `m.login.sso` stage still to do opens its fallback page (`sso_login.md`: "treating the `m.login.sso`
    /// authentication type the same as any other unknown type"), named by the session; without a session there is no
    /// page to open, and a flow listing SSO before a password flow is chosen first.
    @Test func ssoStageOpensItsFallbackPage() throws {
        // Arrange
        let context = UIAContext(homeserver: try HomeserverURL(validating: "https://hs.example"), user: .user("@alice:hs.example"))
        let sso = try Self.challenge(#"{"session":"ses","flows":[{"stages":["m.login.sso"]}]}"#)
        let sessionless = try Self.challenge(#"{"flows":[{"stages":["m.login.sso"]}]}"#)
        let ssoFirst = try Self.challenge(#"{"session":"ses","flows":[{"stages":["m.login.sso"]},{"stages":["m.login.password"]}]}"#)

        // Act
        let opened = UIAPlanner.next(for: sso, supported: .fabric, context: context)
        let withoutSession = UIAPlanner.next(for: sessionless, supported: .fabric, context: context)
        let chosen = UIAPlanner.next(for: ssoFirst, supported: .fabric, context: context)

        // Assert
        let page = try Self.url("https://hs.example/_matrix/client/v3/auth/m.login.sso/fallback/web?session=ses")
        #expect(SupportedAuthStages.fabric.supports(.sso))
        #expect(SupportedAuthStages.parkedOperation.supports(.sso))
        #expect(opened == .completeInBrowser(page, .fallback(.sso)))
        #expect(withoutSession == .unsupported(sessionless.flows))
        #expect(chosen == .completeInBrowser(page, .fallback(.sso)))
    }

    /// A parked operation plans only with stages its sheet can finish: a password flow the server lists after an
    /// email flow is chosen, an email-only challenge is unsupported, and every stage but the email one stays possible.
    @Test func parkedOperationStagesLeaveOutTheEmailStage() throws {
        // Arrange
        let user = UserIdentifier.user("@alice:example.org")
        let context = UIAContext(homeserver: try Self.homeserver(), user: user)
        let emailFirst = try Self.challenge(#"{"session":"s1","flows":[{"stages":["m.login.email.identity"]},{"stages":["m.login.password"]}]}"#)
        let emailOnly = try Self.challenge(#"{"session":"s2","flows":[{"stages":["m.login.email.identity"]}]}"#)
        let others: [AuthStageType] = [.password, .terms, .registrationToken, .dummy, .oauth, .sso, .recaptcha, .msisdn, .unknown("org.example.x")]

        // Act
        let password = UIAPlanner.next(for: emailFirst, supported: .parkedOperation, context: context)
        let unsupported = UIAPlanner.next(for: emailOnly, supported: .parkedOperation, context: context)
        let signInChoice = UIAPlanner.next(for: emailFirst, supported: .fabric, context: context)

        // Assert
        #expect(password == .collectPassword(user))
        #expect(unsupported == .unsupported(emailOnly.flows))
        #expect(signInChoice == .collectEmailAddress)
        #expect(!SupportedAuthStages.parkedOperation.supports(.emailIdentity))
        #expect(others.allSatisfy(SupportedAuthStages.parkedOperation.supports))
    }

    /// The automatic answer of a challenge is `m.login.dummy` or `m.login.terms` without policies when the chosen flow
    /// reaches it, and nothing when the next stage needs the user, when the terms have policies or invalid parameters,
    /// or when no flow can be finished: what an identity operation answers without parking.
    @Test func automaticAnswerIsOnlyTheDummyOrPolicyFreeTermsStage() throws {
        // Arrange
        let dummyAfterPassword = try Self.challenge(
            #"{"session":"s1","completed":["m.login.password"],"flows":[{"stages":["m.login.password","m.login.dummy"]}]}"#)
        let passwordFirst = try Self.challenge(#"{"session":"s2","flows":[{"stages":["m.login.password","m.login.dummy"]}]}"#)
        let emptyTerms = try Self.challenge(
            #"{"session":"s3","flows":[{"stages":["m.login.terms"]}],"params":{"m.login.terms":{"policies":{}}}}"#)
        let termsWithPolicy = try Self.challenge(
            """
            {"session":"s4","flows":[{"stages":["m.login.terms"]}],"params":{"m.login.terms":{"policies":{"tos":{"version":"1","en":{"name":"Terms","url":"https://example.org/tos"}}}}}}
            """)
        let dummyBeforeInvalidTerms = try Self.challenge(
            #"{"session":"s5","flows":[{"stages":["m.login.dummy","m.login.terms"]}],"params":{"m.login.terms":{}}}"#)
        let emailOnly = try Self.challenge(#"{"session":"s6","flows":[{"stages":["m.login.email.identity","m.login.dummy"]}]}"#)

        // Act
        let answers = [dummyAfterPassword, passwordFirst, emptyTerms, termsWithPolicy, dummyBeforeInvalidTerms, emailOnly].map {
            UIAPlanner.automaticAnswer(for: $0, supported: .parkedOperation)
        }

        // Assert
        #expect(answers == [.dummy, nil, .terms, nil, nil, nil])
    }

    /// A challenge from JSON text.
    private static func challenge(_ text: String) throws -> UIAChallenge {
        try UIAChallenge(json: try JSONDocument.parse(Array(text.utf8)).root)
    }
}
