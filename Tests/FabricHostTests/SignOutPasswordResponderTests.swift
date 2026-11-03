import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricHostKit
import Testing

/// The `signOutSessions` line's answers to the sign-out's interactive authentication (PN's control lines, EI 1.9). The
/// line has one password, and `OwnerOperations.follow` asks every challenge the parked intent holds, the same one again
/// after a wrong password included, so the responder alone decides whether a refusing server ends the sign-out or is
/// sent the same password without end. Each case drives the production `InteractiveAuthPrompt` the way `follow` does:
/// the challenge's request goes to the responder and its answer becomes the reply that is submitted or cancels.
struct SignOutPasswordResponderTests {
    /// The account's user.
    static let user = "@me:example.org"
    /// The server's first challenge: one password flow in session `signout`.
    static let firstChallenge = #"{"session":"signout","flows":[{"stages":["m.login.password"]}],"params":{}}"#
    /// The server's answer to a wrong password: the same flow and session with `M_FORBIDDEN`.
    static let refusal =
        #"{"errcode":"M_FORBIDDEN","error":"Invalid password","session":"signout","completed":[],"flows":[{"stages":["m.login.password"]}],"params":{}}"#
    /// More rounds than an ending sign-out ever needs, so a responder that never stops fails instead of hanging.
    static let roundLimit = 10

    /// A server that refuses the password every time: the line submits it once, as an `m.login.password` stage in the
    /// challenge's session, and cancels the challenge the refusal brings, so one request carries the password.
    @Test func serverThatRefusesThePasswordEveryTimeGetsItOnce() async throws {
        // Arrange
        let responder = SignOutPasswordResponder(password: Passphrase("wrong horse"))
        let context = UIAContext(homeserver: try HomeserverURL(validating: "https://example.org"), user: .user(Self.user))
        let refusal = try Self.challenge(Self.refusal)
        var challenge = try Self.challenge(Self.firstChallenge)
        var submitted: [InteractiveAuthAttempt] = []
        var end: InteractiveAuthPromptOutcome?

        // Act
        for _ in 0..<Self.roundLimit where end == nil {
            let prompt = InteractiveAuthPrompt(challenge: challenge, context: context)
            let outcome = prompt.reply(to: await responder.respond(to: prompt.request))
            if case .reply(.submit(let attempt)) = outcome {
                submitted.append(attempt)
                challenge = refusal
            } else {
                end = outcome
            }
        }

        // Assert
        let password = UIAAuthData(
            session: try UIASessionID("signout"), stage: .password(identifier: .user(Self.user), password: Passphrase("wrong horse")))
        #expect(submitted == [InteractiveAuthAttempt(auth: password, completedBefore: [])])
        #expect(end == .reply(.cancel))
    }

    /// The first password stage, which no attempt preceded, gets the line's password; a stage that is not a password
    /// is cancelled rather than answered with it.
    @Test func firstPasswordStageGetsThePasswordAndOtherStagesAreCancelled() async throws {
        // Arrange
        let responder = SignOutPasswordResponder(password: Passphrase("correct horse"))
        let session = try UIASessionID("signout")
        let password = UIAStageRequest(session: session, step: .collectPassword(.user(Self.user)), previousAttempt: .none)
        let token = UIAStageRequest(session: session, step: .collectRegistrationToken, previousAttempt: .none)

        // Act
        let answers = [await responder.respond(to: password), await responder.respond(to: token)]

        // Assert
        #expect(answers == [.password(Passphrase("correct horse")), .cancel])
    }

    /// The challenge of the JSON text `text`, as the transport decodes a 401.
    static func challenge(_ text: String) throws -> UIAChallenge {
        try UIAChallenge(json: try JSONDocument.parse(Array(text.utf8)).root)
    }
}
