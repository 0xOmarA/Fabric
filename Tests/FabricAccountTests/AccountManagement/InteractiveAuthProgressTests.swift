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

    /// Terms whose policy has no version park the operation with the problem shown: the sheet's prompt never turns an
    /// acceptance into a submission, and only the user's cancel replies.
    @Test func invalidTermsParkAndNeverSubmitAnAcceptance() throws {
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
        let shown = UIAStageRequest(session: try UIASessionID("s5"), step: .invalidParameters(TermsFixtures.versionlessProblem), previousAttempt: .none)
        #expect(step == .askUser(.awaitingUser(challenge)))
        #expect(prompt.request == shown)
        #expect(accepted == .askAgain(shown))
        #expect(password == .askAgain(shown))
        #expect(cancel == .reply(.cancel))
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
            ChangePasswordOperation(newPassword: Passphrase("new"), otherSessions: .keep),
            DeactivateAccountOperation(erasure: .eraseContent), AdministrativeContactOperation.add(ValidatedContact(sid: "sid", clientSecret: "secret")),
            AdministrativeContactOperation.remove(medium: .email, address: "alice@example.org"),
            ProfileEditOperation.set(field: "displayname", value: "Alice"), ProfileEditOperation.remove(field: "avatar_url"),
            AdminModerationOperation(user: try UserId("@spam:example.org"), action: .suspend(.on)), LogoutAllOperation(),
            AdministrativeContactOperation.bind(
                IdentityServerBinding(
                    contact: ValidatedContact(sid: "sid", clientSecret: "secret"), identityServer: "id.example.org", identityServerToken: "token")),
            AdministrativeContactOperation.unbind(medium: .msisdn, address: "447700900000", identityServer: .remembered),
            AdministrativeContactOperation.unbind(medium: .email, address: "alice@example.org", identityServer: .named("id.example.org")),
        ]

        // Act
        let roundTrips = try operations.map { try Self.roundTrips($0) }

        // Assert
        #expect(roundTrips == Array(repeating: true, count: operations.count))
        #expect(ChangePasswordOperation(newPassword: Passphrase("new"), otherSessions: .keep).otherSessions == .keep)
    }

    /// Whether `operation` and a payload of it decode back equal.
    private static func roundTrips<Operation: AccountOperation>(_ operation: Operation) throws -> Bool {
        let payload = AccountOperationPayload(operation: operation, authentication: .awaitingUser(UIAChallenge(session: nil, flows: [])))
        let decodedOperation = try Operation(json: try JSONDocument.parse(operation.jsonValue().encoded()).root)
        let decodedPayload = try AccountOperationPayload<Operation>(json: try JSONDocument.parse(payload.jsonValue().encoded()).root)
        return decodedOperation == operation && decodedPayload == payload
    }
}
