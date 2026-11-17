import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import Testing

/// The signed-out password reset (`password_management.yaml`, EI 1.34): the token request, then the unauthenticated
/// `POST /account/password` that learns the interactive session and answers the identity stage of the medium with
/// the validation. Weaker oracle: answers are scripted from the specification; the integration suite runs the reset
/// through the sign-in sheet against the fault proxy's emulated server and tuwunel.
struct PasswordResetTests {
    /// The homeserver of every scenario.
    private static let homeserver = try! HomeserverURL(validating: "https://matrix.example.org")
    /// Its hosts.
    private static let hosts = ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil)
    /// The server's interactive-authentication session.
    private static let interactive = try! UIASessionID("uia-1")

    /// The challenge of a server that resets by `stages`.
    private static func challenge(_ stages: [AuthStageType], error: StageError = .none) -> NetworkFailure {
        .interactiveAuthRequired(UIAChallenge(session: interactive, flows: [UIAFlow(stages: stages)], stageError: error))
    }

    /// Resend (audit once-and-order-3, N-2) sends the same client secret with `send_attempt` one higher, so the server
    /// keeps the validation session (the same `sid`) and the earlier email stays good, and keeps the interactive session
    /// an earlier attempt learned.
    @Test func resendSendsTheSameSecretWithTheNextAttemptAndKeepsTheSession() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.requestTokenToResetPasswordEmail, .value(RequestTokenResponse(sid: "sid-1")), times: 2)
        sender.script(.changePassword, .failure(Self.challenge([.emailIdentity])), times: 2)
        let reset = PasswordReset(sender: sender)
        guard case .sent(let first) = try await reset.request(.email("alice@example.org"), hosts: Self.hosts) else {
            Issue.record("the token request was not sent")
            return
        }
        guard case .awaitingValidation(let waiting) = try await reset.reset(first, to: try StrongPassword("New-secret-1"), otherSessions: .signOut)
        else {
            Issue.record("the reset did not wait for the link")
            return
        }

        // Act
        let resent = try await reset.resend(waiting)

        // Assert
        let bodies = try sender.requests(.requestTokenToResetPasswordEmail).map { try JSONDocument.parse(try #require($0.body)).root }
        guard case .sent(let again) = resent else {
            Issue.record("the resend was not sent")
            return
        }
        #expect(try bodies.map { try $0.decode(String.self, at: "client_secret") } == [first.validation.clientSecret, first.validation.clientSecret])
        #expect(try bodies.map { try $0.decode(Int64.self, at: "send_attempt") } == [1, 2])
        #expect(again.validation.sid == "sid-1")
        #expect(again.interactiveSession == waiting.interactiveSession)
        #expect(again.interactiveSession != nil)
        #expect(again.send == ResetSend(clientSecret: first.validation.clientSecret, attempt: 2))
    }

    /// An email reset asks once without `auth` to learn the session, then answers `m.login.email.identity` with the
    /// validation's `sid` and client secret in that session; both requests are anonymous, sign the other sessions
    /// out by default, and nothing signs in.
    @Test func resetAsksForTheSessionThenAnswersTheEmailStageAnonymously() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.requestTokenToResetPasswordEmail, .value(RequestTokenResponse(sid: "sid-1")))
        sender.script(.changePassword, .failure(Self.challenge([.emailIdentity])))
        sender.script(.changePassword, .value(JSONObject()))
        let reset = PasswordReset(sender: sender)
        guard case .sent(let session) = try await reset.request(.email("alice@example.org"), hosts: Self.hosts) else {
            Issue.record("the token request was not sent")
            return
        }

        // Act
        let outcome = try await reset.reset(session, to: try StrongPassword("New-secret-1"), otherSessions: .signOut)

        // Assert
        let changes = sender.requests(.changePassword)
        let first = try JSONDocument.parse(try #require(changes.first?.body)).root
        let second = try JSONDocument.parse(try #require(changes.last?.body)).root
        #expect(outcome == .changed)
        #expect(session.proof == .followLink)
        #expect(changes.count == 2)
        #expect(sender.requests.allSatisfy { $0.scope == .anonymous(Self.homeserver) })
        #expect(first["auth"] == nil)
        #expect(try first.decode(String.self, at: "new_password") == "New-secret-1")
        #expect(try first.decode(Bool.self, at: "logout_devices") == true)
        #expect(try second.member("auth").decode(String.self, at: "type") == "m.login.email.identity")
        #expect(try second.member("auth").decode(String.self, at: "session") == "uia-1")
        #expect(try second.member("auth").member("threepid_creds").decode(String.self, at: "sid") == "sid-1")
        #expect(try second.member("auth").member("threepid_creds").decode(String.self, at: "client_secret") == session.validation.clientSecret)
        #expect(sender.requests(.login).isEmpty)
    }

    /// Before the link is followed the server still wants the stage (`M_UNAUTHORIZED` with the flows): the outcome
    /// asks to follow the link and keeps the validation and the interactive session, and the next attempt with it
    /// sends only the stage answer, with no new token request.
    @Test func resetBeforeTheLinkIsFollowedKeepsTheSessionForTheNextAttempt() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.requestTokenToResetPasswordEmail, .value(RequestTokenResponse(sid: "sid-1")))
        sender.script(.changePassword, .failure(Self.challenge([.emailIdentity])))
        sender.script(.changePassword, .failure(Self.challenge([.emailIdentity], error: .rejected(.unauthorized))))
        sender.script(.changePassword, .value(JSONObject()))
        let reset = PasswordReset(sender: sender)
        guard case .sent(let session) = try await reset.request(.email("alice@example.org"), hosts: Self.hosts) else {
            Issue.record("the token request was not sent")
            return
        }

        // Act
        let early = try await reset.reset(session, to: try StrongPassword("New-secret-1"), otherSessions: .keep)
        guard case .awaitingValidation(let kept) = early else {
            Issue.record("expected to wait for the link, got \(early)")
            return
        }
        let later = try await reset.reset(kept, to: try StrongPassword("New-secret-1"), otherSessions: .keep)

        // Assert
        let changes = sender.requests(.changePassword)
        let last = try JSONDecodingTestSupport.root(of: changes.last)
        #expect(kept.validation == session.validation)
        #expect(kept.interactiveSession == Self.interactive)
        #expect(later == .changed)
        #expect(changes.count == 3)
        #expect(sender.requests(.requestTokenToResetPasswordEmail).count == 1)
        #expect(try last.member("auth").decode(String.self, at: "session") == "uia-1")
        #expect(try last.decode(Bool.self, at: "logout_devices") == false)
    }

    /// A phone reset whose answer names a `submit_url` asks for the code, and its reset answers `m.login.msisdn`,
    /// the stage the general UIA engine does not complete.
    @Test func phoneResetAnswersTheMsisdnStage() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(
            .requestTokenToResetPasswordMSISDN,
            .value(RequestTokenResponse(sid: "sid-9", submitUrl: "https://matrix.example.org/_synapse/client/submit")))
        sender.script(.changePassword, .failure(Self.challenge([.msisdn])))
        sender.script(.changePassword, .value(JSONObject()))
        let reset = PasswordReset(sender: sender)
        guard case .sent(let session) = try await reset.request(.phone(PhoneNumber(country: "GB", number: "07700900000")), hosts: Self.hosts)
        else {
            Issue.record("the token request was not sent")
            return
        }

        // Act
        let outcome = try await reset.reset(session, to: try StrongPassword("New-secret-1"), otherSessions: .signOut)

        // Assert
        let last = try JSONDecodingTestSupport.root(of: sender.requests(.changePassword).last)
        #expect(session.proof == .enterCode)
        #expect(outcome == .changed)
        #expect(try last.member("auth").decode(String.self, at: "type") == "m.login.msisdn")
        #expect(try last.member("auth").member("threepid_creds").decode(String.self, at: "sid") == "sid-9")
    }

    /// A server whose flows have no flow of the medium's stage alone does not offer the reset, and no stage answer
    /// is sent; a server that wants an access token does not either.
    @Test func serverWithoutTheMediumsStageDoesNotOfferTheReset() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.changePassword, .failure(Self.challenge([.password])))
        sender.script(.changePassword, .failure(Self.challenge([.emailIdentity, .password])))
        sender.script(.changePassword, .failure(.rejected(.missingToken, status: 401)))
        let reset = PasswordReset(sender: sender)
        let session = PasswordResetSession(
            contact: .email("alice@example.org"), validation: ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: nil),
            hosts: Self.hosts, interactiveSession: nil)

        // Act
        var outcomes: [PasswordResetOutcome] = []
        for _ in 0..<3 {
            outcomes.append(try await reset.reset(session, to: try StrongPassword("New-secret-1"), otherSessions: .signOut))
        }

        // Assert
        #expect(outcomes == [.notOffered, .notOffered, .notOffered])
        #expect(sender.requests(.changePassword).count == 3)
        #expect(sender.requests(.changePassword).allSatisfy { !$0.text.contains("threepid_creds") })
    }

    /// The server's refusals are typed: a weak password, a contact no longer on the account; a refused token request
    /// for an unknown or refused contact or an unserved medium is an outcome too, and a connection failure is thrown.
    @Test func refusalsAreTypedOutcomes() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.changePassword, .failure(.rejected(.weakPassword, status: 400)))
        sender.script(.changePassword, .failure(.rejected(.threepidNotFound, status: 400)))
        sender.script(.requestTokenToResetPasswordEmail, .failure(.rejected(.threepidNotFound, status: 400)))
        sender.script(.requestTokenToResetPasswordEmail, .failure(.rejected(.threepidDenied, status: 403)))
        sender.script(.requestTokenToResetPasswordMSISDN, .failure(.rejected(.unrecognized, status: 404)))
        sender.script(.requestTokenToResetPasswordEmail, .failure(.connectivity(.noPath)))
        let reset = PasswordReset(sender: sender)
        let session = PasswordResetSession(
            contact: .email("alice@example.org"), validation: ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: nil),
            hosts: Self.hosts, interactiveSession: Self.interactive)

        // Act
        let weak = try await reset.reset(session, to: try StrongPassword("Server-says-weak-1"), otherSessions: .signOut)
        let gone = try await reset.reset(session, to: try StrongPassword("Long-enough-2"), otherSessions: .signOut)
        let unknown = try await reset.request(.email("nobody@example.org"), hosts: Self.hosts)
        let refused = try await reset.request(.email("alice@example.org"), hosts: Self.hosts)
        let unserved = try await reset.request(.phone(PhoneNumber(country: "GB", number: "07700900000")), hosts: Self.hosts)
        let offline: NetworkFailure?
        do throws(NetworkFailure) {
            _ = try await reset.request(.email("alice@example.org"), hosts: Self.hosts)
            offline = nil
        } catch {
            offline = error
        }

        // Assert
        #expect(weak == .weakPassword)
        #expect(gone == .contactNotFound)
        #expect(unknown == .contactNotFound)
        #expect(refused == .contactRefused)
        #expect(unserved == .notOffered)
        #expect(offline == .connectivity(.noPath))
    }
}

/// Parsing a recorded request body.
private enum JSONDecodingTestSupport {
    /// The root of `request`'s JSON body.
    static func root(of request: SentRequest?) throws -> JSONView {
        try JSONDocument.parse(try #require(request?.body)).root
    }
}
