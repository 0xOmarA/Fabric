import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import Testing

/// The validation-token requests keep the answer's `submit_url`, and a typed code goes only there, unchanged, with no
/// access token, and only to a host the user trusts (`request_token_response.yaml`, identity service submitToken;
/// ES 1.4.3). Weaker oracle: answers are scripted from the specification; the integration suite submits to the fault
/// proxy's emulated server.
struct ValidationTokensTests {
    /// The homeserver of every scenario.
    private static let homeserver = try! HomeserverURL(validating: "https://matrix.example.org")
    /// The hosts of a homeserver with an identity server and no authorisation server.
    private static let hosts = ValidationHosts(
        homeserver: homeserver, identityServer: try! IdentityServerURL(validating: "https://id.example.org"), issuer: nil)
    /// A `submit_url` on the homeserver.
    private static let submitURL = "https://matrix.example.org/_matrix/client/unstable/add_threepid/msisdn/submit_token"

    /// A phone token answer naming a `submit_url` keeps it, and the code typed with spaces around and inside goes to
    /// exactly that URL as `{sid, client_secret, token}`, byte for byte, under the anonymous scope of an endpoint that
    /// takes no token.
    @Test func submitURLIsKeptAndTheTokenIsSentUnchangedWithoutAnAccessToken() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.requestTokenToResetPasswordMSISDN, .value(RequestTokenResponse(sid: "sid-1", submitUrl: Self.submitURL)))
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        let tokens = ValidationTokens(sender: sender)
        let validation = try await tokens.passwordResetPhone(
            PhoneNumber(country: "GB", number: "07700900000"), at: Self.homeserver, trace: .random())

        // Act
        let outcome = try await tokens.submit(token: try ValidationCode(" 12 34 "), for: validation, hosts: Self.hosts, trace: .random())

        // Assert
        let submission = try #require(sender.requests(.submitValidationToken).first)
        #expect(validation.submitURL == (try EndpointURL(Self.submitURL)))
        #expect(outcome == .validated)
        #expect(submission.target == Self.submitURL)
        #expect(submission.scope == .anonymous(Self.homeserver))
        #expect(SubmitValidationToken.auth == .none)
        #expect(submission.text == #"{"sid":"sid-1","client_secret":"\#(validation.clientSecret)","token":" 12 34 "}"#)
    }

    /// A `submit_url` on a host the server merely named, plain `http` to the secure homeserver's own host, and
    /// credentials in the URL are refused without any request; the identity server the server declared is admitted.
    @Test func submitURLOnAnUndeclaredHostIsRefusedWithoutARequest() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: true)))
        let tokens = ValidationTokens(sender: sender)
        let elsewhere = try EndpointURL("https://collector.example.net/submit_token")
        let plain = try EndpointURL("http://matrix.example.org/submit_token")
        let credentials = try EndpointURL("https://user:pass@matrix.example.org/submit_token")
        let identity = try EndpointURL("https://id.example.org/_matrix/identity/v2/validate/msisdn/submitToken")
        let code = try ValidationCode("123456")

        // Act
        var outcomes: [TokenSubmission] = []
        for url in [elsewhere, plain, credentials] {
            let validation = ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: url)
            outcomes.append(try await tokens.submit(token: code, for: validation, hosts: Self.hosts, trace: .random()))
        }
        let refusedRequests = sender.requests(.submitValidationToken).count
        let admitted = try await tokens.submit(
            token: code, for: ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: identity), hosts: Self.hosts,
            trace: .random())

        // Assert
        #expect(outcomes == [.untrustedSubmitURL(elsewhere), .untrustedSubmitURL(plain), .untrustedSubmitURL(credentials)])
        #expect(refusedRequests == 0)
        #expect(admitted == .validated)
        #expect(sender.requests(.submitValidationToken).map(\.target) == [identity.text])
    }

    /// An answer without `submit_url` means the server validates without the client: the validation has no submit
    /// URL and a typed code is never sent; the user follows the link.
    @Test func tokenResponseWithoutSubmitURLWaitsForTheLink() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.requestTokenToResetPasswordEmail, .value(RequestTokenResponse(sid: "sid-2")))
        let tokens = ValidationTokens(sender: sender)
        let validation = try await tokens.passwordResetEmail("alice@example.org", at: Self.homeserver, trace: .random())

        // Act
        let outcome = try await tokens.submit(token: try ValidationCode("123456"), for: validation, hosts: Self.hosts, trace: .random())

        // Assert
        #expect(validation.sid == "sid-2")
        #expect(validation.submitURL == nil)
        #expect(outcome == .validatesByLink)
        #expect(sender.requests(.submitValidationToken).isEmpty)
    }

    /// The server's answers about a code are typed outcomes: `success: false` and `M_TOKEN_INCORRECT` are a wrong
    /// code, `M_SESSION_EXPIRED` an ended session and a 429 too many attempts; any other refusal is thrown as it is.
    @Test func refusedCodesBecomeTypedOutcomes() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.submitValidationToken, .value(ValidationTokenResponse(success: false)))
        sender.script(.submitValidationToken, .failure(.rejected(.unrecognizedCode(try ErrorCode("M_TOKEN_INCORRECT")), status: 400)))
        sender.script(.submitValidationToken, .failure(.rejected(.unrecognizedCode(try ErrorCode("M_SESSION_EXPIRED")), status: 400)))
        sender.script(.submitValidationToken, .failure(.rateLimited(retryAfter: .seconds(30))))
        sender.script(.submitValidationToken, .failure(.rejected(.forbidden, status: 403)))
        let tokens = ValidationTokens(sender: sender)
        let validation = ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: try EndpointURL(Self.submitURL))
        let code = try ValidationCode("123456")

        // Act
        var outcomes: [TokenSubmission] = []
        for _ in 0..<4 {
            outcomes.append(try await tokens.submit(token: code, for: validation, hosts: Self.hosts, trace: .random()))
        }
        let thrown: NetworkFailure?
        do throws(NetworkFailure) {
            _ = try await tokens.submit(token: code, for: validation, hosts: Self.hosts, trace: .random())
            thrown = nil
        } catch {
            thrown = error
        }

        // Assert
        #expect(outcomes == [.wrongCode, .wrongCode, .sessionExpired, .tooManyAttempts])
        #expect(thrown == .rejected(.forbidden, status: 403))
    }

    /// A code is refused before any request when it is empty or longer than 255 code points, counted as code points
    /// and not bytes or characters: 256 ASCII digits are too long, while 255 code points of a character outside the
    /// Basic Multilingual Plane (four UTF-8 bytes each) are still a valid code.
    @Test func emptyOrOverlongCodeIsRefusedLocally() throws {
        // Arrange
        let longest = String(repeating: "😀", count: 255)
        let digits = String(repeating: "1", count: 256)

        // Act
        let empty = Result { () throws(ValidationCodeError) in try ValidationCode("") }
        let overlong = Result { () throws(ValidationCodeError) in try ValidationCode(longest + "1") }
        let overlongDigits = Result { () throws(ValidationCodeError) in try ValidationCode(digits) }
        let accepted = try ValidationCode(longest)

        // Assert
        #expect(empty.failure == .empty)
        #expect(overlong.failure == .tooLong)
        #expect(overlongDigits.failure == .tooLong)
        #expect(accepted.revealForSubmission() == longest)
    }

    /// A `submit_url` that is not an absolute `http` or `https` URL is a protocol violation of the token answer, never
    /// a silent fall-back to waiting for a link.
    @Test func malformedSubmitURLIsAProtocolViolation() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.requestTokenTo3PIDMSISDN, .value(RequestTokenResponse(sid: "sid-3", submitUrl: "/relative/submit")))
        let tokens = ValidationTokens(sender: sender)
        let number = try PhoneNumber(country: "GB", number: "07700900000")

        // Act
        let failure: NetworkFailure?
        do throws(NetworkFailure) {
            _ = try await tokens.contactPhone(number, at: Self.homeserver, trace: .random())
            failure = nil
        } catch {
            failure = error
        }

        // Assert
        guard case .protocolViolation(.malformed) = failure else {
            Issue.record("expected a malformed answer, got \(String(describing: failure))")
            return
        }
    }

    /// The trusted hosts of a discovered OAuth server are its base URL, its declared identity server and its issuer;
    /// a local insecure homeserver admits plain `http` on its own host and port only.
    @Test func validationHostsAreTheHomeserverItsIdentityServerAndItsIssuer() throws {
        // Arrange
        let secure = ValidationHosts(
            homeserver: Self.homeserver, identityServer: try IdentityServerURL(validating: "https://id.example.org"),
            issuer: "https://auth.example.org/")
        let local = ValidationHosts(homeserver: try HomeserverURL(validating: "http://127.0.0.1:8008"), identityServer: nil, issuer: nil)

        // Act
        let admitted = try [
            "https://matrix.example.org/submit", "https://ID.example.org/submit", "https://auth.example.org/submit",
            "https://other.example.org/submit",
        ].map { secure.admits(try EndpointURL($0)) }
        let localAdmitted = try ["http://127.0.0.1:8008/submit", "http://127.0.0.1:9000/submit", "http://127.0.0.2:8008/submit"]
            .map { local.admits(try EndpointURL($0)) }

        // Assert
        #expect(admitted == [true, true, true, false])
        #expect(localAdmitted == [true, false, false])
    }
}

extension Result {
    /// The failure, or `nil` on success.
    fileprivate var failure: Failure? {
        if case .failure(let error) = self {
            return error
        }
        return nil
    }
}
