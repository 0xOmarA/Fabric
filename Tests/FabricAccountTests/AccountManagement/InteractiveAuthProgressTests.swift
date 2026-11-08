import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

/// The UIA progress of parked account operations (ES 1.2.3, EI 1.9): what each challenge leads to, what the
/// sheet replies, and that everything persisted survives its JSON form.
struct InteractiveAuthProgressTests {
    /// The context of alice's account.
    static var context: UIAContext {
        get throws { UIAContext(homeserver: try HomeserverURL(validating: "https://example.org"), user: .user("@alice:example.org")) }
    }

    /// A dummy stage goes out at once; a challenge that answers the dummy with the same completed stages parks
    /// for the user instead of looping.
    @Test func dummyStageIsSubmittedAtOnceAndARepeatedDummyParks() throws {
        // Arrange
        let challenge = UIAChallenge(session: try UIASessionID("s1"), flows: [UIAFlow(stages: [.dummy])])

        // Act
        let first = InteractiveAuthProgress.notStarted.receiving(challenge, in: try Self.context)
        guard case .submit(let submitting) = first else {
            Issue.record("the dummy stage was not submitted: \(first)")
            return
        }
        let second = submitting.receiving(challenge, in: try Self.context)

        // Assert
        #expect(submitting.submission == .auth(UIAAuthData(session: try UIASessionID("s1"), stage: .dummy)))
        #expect(second == .askUser(.awaitingUser(challenge)))
    }

    /// A password challenge parks; the sheet's prompt asks for the password of the account's user and replies
    /// with a password stage answer in the challenge's session; a cancel replies with a cancellation.
    @Test func passwordChallengeParksAndThePromptAnswersInTheSameSession() throws {
        // Arrange
        let challenge = UIAChallenge(session: try UIASessionID("s2"), flows: [UIAFlow(stages: [.password])])
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)

        // Act
        let step = InteractiveAuthProgress.notStarted.receiving(challenge, in: try Self.context)
        let reply = prompt.reply(to: .password(Passphrase("hunter2")))
        let cancel = prompt.reply(to: .cancel)

        // Assert
        #expect(step == .askUser(.awaitingUser(challenge)))
        #expect(prompt.request.step == .collectPassword(.user("@alice:example.org")))
        #expect(
            reply
                == .reply(
                    .submit(
                        InteractiveAuthAttempt(
                            auth: UIAAuthData(
                                session: try UIASessionID("s2"), stage: .password(identifier: .user("@alice:example.org"), password: Passphrase("hunter2"))),
                            completedBefore: []))))
        #expect(cancel == .reply(.cancel))
    }

    /// A browser stage (`m.oauth`) asks the sheet to open the page and, once it closed, replies with the session
    /// alone.
    @Test func browserStageRepliesWithTheSessionAloneOnceClosed() throws {
        // Arrange
        let params = UIAParams(raw: JSONObject(members: [JSONObject.Member(key: "m.oauth", value: ["url": "https://example.org/account"])]))
        let challenge = UIAChallenge(session: try UIASessionID("s3"), flows: [UIAFlow(stages: [.oauth])], params: params)
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)

        // Act
        let reply = prompt.browserClosed()

        // Assert
        #expect(reply == .reply(.submit(InteractiveAuthAttempt(auth: UIAAuthData(session: try UIASessionID("s3"), stage: .sessionOnly), completedBefore: []))))
    }

    /// Terms whose policy has no version can never be answered from the sheet: the prompt names the problem as its
    /// impasse, and any answer but cancel ends the operation with it instead of submitting an acceptance or asking
    /// again.
    @Test func invalidTermsEndTheParkedOperationWithoutSubmittingAnAcceptance() throws {
        // Arrange
        let challenge = UIAChallenge(
            session: try UIASessionID("s5"), flows: [UIAFlow(stages: [.password, .terms])], params: try TermsFixtures.versionlessParams())
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)

        // Act
        let step = InteractiveAuthProgress.notStarted.receiving(challenge, in: try Self.context)
        let accepted = prompt.reply(to: .acceptedTerms)
        let password = prompt.reply(to: .password(Passphrase("hunter2")))
        let cancel = prompt.reply(to: .cancel)

        // Assert
        #expect(step == .askUser(.awaitingUser(challenge)))
        #expect(prompt.impasse == .invalidParameters(TermsFixtures.versionlessProblem))
        #expect(accepted == .end(.invalidParameters(TermsFixtures.versionlessProblem)))
        #expect(password == .end(.invalidParameters(TermsFixtures.versionlessProblem)))
        #expect(cancel == .reply(.cancel))
    }

    /// A parked operation cannot validate an email address, so with an email flow listed before a password flow the
    /// sheet asks for the password.
    @Test func parkedPromptPrefersAPasswordFlowListedAfterAnEmailFlow() throws {
        // Arrange
        let challenge = UIAChallenge(session: try UIASessionID("s6"), flows: [UIAFlow(stages: [.emailIdentity]), UIAFlow(stages: [.password])])
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)

        // Act
        let request = prompt.request
        let reply = prompt.reply(to: .password(Passphrase("hunter2")))

        // Assert
        #expect(request.step == .collectPassword(.user("@alice:example.org")))
        #expect(prompt.impasse == nil)
        guard case .reply(.submit(let attempt)) = reply else {
            Issue.record("the password was not submitted: \(reply)")
            return
        }
        #expect(attempt.auth.stage == .password(identifier: .user("@alice:example.org"), password: Passphrase("hunter2")))
    }

    /// A challenge whose only flow needs an email address ends typed at the first answer: a sheet that keeps answering
    /// with an address gets a terminal outcome in one round, never the same request again.
    @Test func parkedPromptWithOnlyAnEmailFlowEndsTypedInsteadOfAskingAgain() throws {
        // Arrange
        let flows = [UIAFlow(stages: [.emailIdentity])]
        let challenge = UIAChallenge(session: try UIASessionID("s7"), flows: flows)
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)

        // Act
        let step = InteractiveAuthProgress.notStarted.receiving(challenge, in: try Self.context)
        let reply = prompt.reply(to: .emailAddress("alice@example.org"))

        // Assert
        #expect(step == .askUser(.awaitingUser(challenge)))
        #expect(prompt.impasse == .unsupported(flows))
        #expect(reply == .end(.unsupported(flows)))
    }

    /// Terms whose `policies` object is empty go out at once as `m.login.terms`; a challenge that asks for them again
    /// with the same completed stages parks, and its prompt ends the operation as making no progress, as a repeated
    /// dummy stage does.
    @Test func emptyTermsAreSubmittedAtOnceAndARepeatEndsTyped() throws {
        // Arrange
        let terms = UIAChallenge(session: try UIASessionID("s8"), flows: [UIAFlow(stages: [.terms])], params: try TermsFixtures.emptyParams())
        let dummy = UIAChallenge(session: try UIASessionID("s9"), flows: [UIAFlow(stages: [.dummy])])

        // Act
        let first = InteractiveAuthProgress.notStarted.receiving(terms, in: try Self.context)
        guard case .submit(let submitting) = first else {
            Issue.record("the empty terms were not submitted: \(first)")
            return
        }
        let repeated = submitting.receiving(terms, in: try Self.context)
        let termsEnd = InteractiveAuthPrompt(challenge: terms, context: try Self.context).reply(to: .acceptedTerms)
        let dummyEnd = InteractiveAuthPrompt(challenge: dummy, context: try Self.context).reply(to: .password(Passphrase("hunter2")))

        // Assert
        #expect(submitting.submission == .auth(UIAAuthData(session: try UIASessionID("s8"), stage: .terms)))
        #expect(repeated == .askUser(.awaitingUser(terms)))
        #expect(termsEnd == .end(.noProgress(.terms)))
        #expect(dummyEnd == .end(.noProgress(.dummy)))
    }

    /// An account that can only re-authenticate through single sign-on (`m.login.sso`) parks a device deletion with
    /// the stage's fallback page; Continue in Browser opens that page and asks for Done, and Done replies with an
    /// `auth` of the session alone, which the next attempt carries.
    @Test func ssoOnlyAccountCompletesUIAThroughTheFallbackPage() throws {
        // Arrange
        let session = try UIASessionID("ses")
        let challenge = UIAChallenge(session: session, flows: [UIAFlow(stages: [.sso])])
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=ses"))
        let parked = InteractiveAuthProgress.notStarted.receiving(challenge, in: try Self.context)

        // Act
        let opened = prompt.reply(to: .openBrowserPage)
        let done = prompt.reply(to: .browserFinished)

        // Assert
        let shown = UIAStageRequest(session: session, step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none)
        #expect(parked == .askUser(.awaitingUser(challenge)))
        #expect(prompt.request == shown)
        #expect(opened == .openPage(page, shown.with(browser: .opened)))
        guard case .reply(.submit(let attempt)) = done else {
            Issue.record("Done did not reply: \(done)")
            return
        }
        let payload = AccountOperationPayload(operation: DeleteDevicesOperation(devices: [try DeviceId("OLDLAPTOP")]), authentication: .submitting(attempt))
        #expect(payload.authentication.submission == .auth(UIAAuthData(session: session, stage: .sessionOnly)))
        #expect(attempt.auth.jsonValue() == ["session": "ses"])
    }

    /// The `m.oauth` stage opens the account-management URL its parameters name, and a stage type Fabric does not know
    /// opens its fallback page.
    @Test func browserStagesOpenTheOAuthURLOrTheFallbackPage() throws {
        // Arrange
        let params = UIAParams(raw: JSONObject(members: [JSONObject.Member(key: "m.oauth", value: ["url": "https://example.org/account"])]))
        let oauth = InteractiveAuthPrompt(
            challenge: UIAChallenge(session: try UIASessionID("s10"), flows: [UIAFlow(stages: [.oauth])], params: params), context: try Self.context)
        let unknown = InteractiveAuthPrompt(
            challenge: UIAChallenge(session: try UIASessionID("s11"), flows: [UIAFlow(stages: [.unknown("org.example.custom")])]),
            context: try Self.context)
        let account = try #require(URL(string: "https://example.org/account"))
        let fallback = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/org.example.custom/fallback/web?session=s11"))

        // Act
        let oauthOpened = oauth.reply(to: .openBrowserPage)
        let unknownOpened = unknown.reply(to: .openBrowserPage)

        // Assert
        #expect(oauthOpened == .openPage(account, oauth.request.with(browser: .opened)))
        #expect(oauth.request.step == .completeInBrowser(account, .accountManagement))
        #expect(unknownOpened == .openPage(fallback, unknown.request.with(browser: .opened)))
        #expect(unknown.request.step == .completeInBrowser(fallback, .fallback(.unknown("org.example.custom"))))
    }

    /// A parked operation has no phone token request of its own, so its phone stage parks for the sheet with the
    /// `m.login.msisdn` fallback page and, once that closed, replies with the session alone.
    @Test func phoneStageOfAParkedOperationOpensItsFallbackPage() throws {
        // Arrange
        let challenge = UIAChallenge(session: try UIASessionID("s5"), flows: [UIAFlow(stages: [.msisdn])])
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: try Self.context)
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.msisdn/fallback/web?session=s5"))

        // Act
        let step = InteractiveAuthProgress.notStarted.receiving(challenge, in: try Self.context)
        let reply = prompt.browserClosed()

        // Assert
        #expect(step == .askUser(.awaitingUser(challenge)))
        #expect(prompt.request.step == .completeInBrowser(page, .fallback(.msisdn)))
        #expect(reply == .reply(.submit(InteractiveAuthAttempt(auth: UIAAuthData(session: try UIASessionID("s5"), stage: .sessionOnly), completedBefore: []))))
    }

    /// Every progress state and reply decodes back from its JSON form.
    @Test func progressAndRepliesRoundTripThroughJSON() throws {
        // Arrange
        let challenge = UIAChallenge(session: try UIASessionID("s4"), flows: [UIAFlow(stages: [.password, .terms])], completed: [.terms])
        let attempt = InteractiveAuthAttempt(
            auth: UIAAuthData(session: try UIASessionID("s4"), stage: .password(identifier: .user("@alice:example.org"), password: Passphrase("pw"))),
            completedBefore: [.terms])
        let states: [InteractiveAuthProgress] = [.notStarted, .awaitingUser(challenge), .submitting(attempt)]
        let replies: [InteractiveAuthReply] = [.submit(attempt), .cancel]

        // Act
        let decodedStates = try states.map { try InteractiveAuthProgress(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }
        let decodedReplies = try replies.map { try InteractiveAuthReply(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(decodedStates == states)
        #expect(decodedReplies == replies)
    }

    /// Every account operation, and its payload with UIA progress, decodes back from its JSON form, so a payload
    /// committed by one process is read by the other unchanged.
    @Test func accountOperationsRoundTripThroughJSON() throws {
        // Arrange
        let device = try DeviceId("OTHERDEVICE")
        let operations: [any AccountOperation] = [
            DeleteDevicesOperation(devices: [device]), RenameDeviceOperation(device: device, name: "Laptop"),
            ChangePasswordOperation(newPassword: try StrongPassword("New-pass-1"), otherSessions: .keep),
            DeactivateAccountOperation(erasure: .eraseContent), AdministrativeContactOperation.add(ValidatedContact(sid: "sid", clientSecret: "secret")),
            AdministrativeContactOperation.remove(medium: .email, address: "alice@example.org"),
            ProfileEditOperation.set(field: "displayname", value: "Alice"), ProfileEditOperation.remove(field: "avatar_url"),
            AdminModerationOperation(user: try UserId("@spam:example.org"), action: .suspend(.on)), LogoutAllOperation(),
            AdministrativeContactOperation.bind(
                IdentityServerBinding(contact: ValidatedContact(sid: "sid", clientSecret: "secret"), server: try IdentityServerURL(validating: "https://id.example.org"))),
            AdministrativeContactOperation.unbind(medium: .msisdn, address: "447700900000", identityServer: .remembered),
            AdministrativeContactOperation.unbind(medium: .email, address: "alice@example.org", identityServer: .named("id.example.org")),
            AdministrativeContactOperation.remove(medium: .msisdn, address: "447700900000", identityServer: .named("id.example.org")),
            DeactivateAccountOperation(erasure: .keepContent, identityServer: .named("id.example.org")),
        ]

        // Act
        let roundTrips = try operations.map { try Self.roundTrips($0) }

        // Assert
        #expect(roundTrips == Array(repeating: true, count: operations.count))
        #expect(ChangePasswordOperation(newPassword: try StrongPassword("New-pass-1"), otherSessions: .keep).otherSessions == .keep)
    }

    /// Whether `operation` and a payload of it decode back equal.
    private static func roundTrips<Operation: AccountOperation>(_ operation: Operation) throws -> Bool {
        let payload = AccountOperationPayload(operation: operation, authentication: .awaitingUser(UIAChallenge(session: nil, flows: [])))
        let decodedOperation = try Operation(json: try JSONDocument.parse(operation.jsonValue().encoded()).root)
        let decodedPayload = try AccountOperationPayload<Operation>(json: try JSONDocument.parse(payload.jsonValue().encoded()).root)
        return decodedOperation == operation && decodedPayload == payload
    }
}
