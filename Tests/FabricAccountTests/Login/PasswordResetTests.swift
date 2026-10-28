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

/// The reset probe of the sign-in page (DESIGN 3.22): an anonymous `POST /account/password` carrying only a fresh,
/// strong placeholder `new_password`, whose answer says whether, and by which media, the server resets a forgotten
/// password, and whether the answer is definitive. Weaker oracle: answers are scripted from the specification; the
/// integration suite probes tuwunel and the fault proxy's emulated server.
struct PasswordResetProbeTests {
    /// The homeserver of every scenario.
    private static let homeserver = try! HomeserverURL(validating: "https://matrix.example.org")

    /// A 401 listing `flows`.
    private static func challenge(_ flows: [[AuthStageType]]) -> NetworkFailure {
        .interactiveAuthRequired(UIAChallenge(session: try! UIASessionID("uia-1"), flows: flows.map { UIAFlow(stages: $0) }, stageError: .none))
    }

    /// The probe's body is `{"new_password": …}` and nothing else (no `auth`, no `logout_devices`), sent without an
    /// access token; the placeholder is 32 characters holding an upper- and a lower-case letter, a digit and a symbol,
    /// and a new one is made for every probe. A 401 whose flows hold the email stage alone offers a reset by email.
    @Test func probeSendsOnlyAFreshStrongPlaceholderWithoutAuthOrToken() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.changePassword, .failure(Self.challenge([[.emailIdentity], [.msisdn, .recaptcha]])), times: 2)
        let reset = PasswordReset(sender: sender)

        // Act
        let answer = await reset.probe(on: Self.homeserver, whenOffline: .failImmediately)
        _ = await reset.probe(on: Self.homeserver, whenOffline: .failImmediately)

        // Assert
        let probes = sender.requests(.changePassword)
        let placeholders = try probes.map { try JSONDocument.parse(try #require($0.body)).root.decode(String.self, at: "new_password") }
        let first = try #require(placeholders.first)
        #expect(answer == .offered(.email))
        #expect(probes.count == 2)
        #expect(probes.allSatisfy { $0.scope == .anonymous(Self.homeserver) })
        #expect(probes.first?.text == #"{"new_password":"\#(first)"}"#)
        #expect(first.count == 32)
        #expect(first.contains { $0.isUppercase } && first.contains { $0.isLowercase } && first.contains { $0.isNumber })
        #expect(first.contains { !$0.isLetter && !$0.isNumber })
        #expect(placeholders.last != first)
    }

    /// The media follow the flows the reset can finish (a flow of the identity stage alone); a 401 with other flows,
    /// a 401 without flows, a 403, a 404, a 2xx and a 400 refusing the body are definitive "no reset"; a 429, a 5xx,
    /// a lost connection and an offline Mac are temporary, each with what decides the retry.
    @Test func probeAnswersAreTheMediaOrDefinitiveOrTemporary() async throws {
        // Arrange
        let sender = ScriptedSender()
        let failures: [NetworkFailure] = [
            Self.challenge([[.emailIdentity], [.msisdn]]), Self.challenge([[.msisdn]]), Self.challenge([[.password], [.emailIdentity, .dummy]]),
            .rejected(.missingToken, status: 401), .rejected(.forbidden, status: 403), .rejected(.unrecognized, status: 404),
            .rejected(.badJson, status: 400), .rateLimited(retryAfter: .seconds(12)), .serverUnavailable(status: 503),
            .outcomeUnknown(.timedOutAfterSend), .connectivity(.noPath),
        ]
        for failure in failures {
            sender.script(.changePassword, .failure(failure))
        }
        sender.script(.changePassword, .value(JSONObject()))
        let reset = PasswordReset(sender: sender)

        // Act
        var answers: [ResetProbeAnswer] = []
        for _ in 0...failures.count {
            answers.append(await reset.probe(on: Self.homeserver, whenOffline: .failImmediately))
        }

        // Assert
        #expect(
            answers == [
                .offered(.emailAndPhone), .offered(.phone), .notOffered, .notOffered, .notOffered, .notOffered, .notOffered,
                .temporary(.rateLimited(retryAfter: .seconds(12))), .temporary(.unavailable), .temporary(.unavailable),
                .temporary(.offline), .notOffered,
            ])
    }
}

/// Parsing a recorded request body.
private enum JSONDecodingTestSupport {
    /// The root of `request`'s JSON body.
    static func root(of request: SentRequest?) throws -> JSONView {
        try JSONDocument.parse(try #require(request?.body)).root
    }
}
