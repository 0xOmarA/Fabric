import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import Testing

/// The one request that ends a session at the server (EI 1.11 `serverLogout`, RFC 7009, MSC4254): which requests
/// go out for each kind of session, in which order, with which fields, and what each answer means for the step.
/// Weaker oracle: the answers are scripted; `LogoutJournalIntegrationTests` ends an OAuth session at tuwunel.
struct ServerLogoutRequestTests {
    /// An OAuth session with a refresh token is ended by exactly two revocations at the persisted endpoint, the
    /// access token first and then the refresh token, each with its type hint and the persisted client ID, sent
    /// anonymously; no `POST /logout` goes out.
    @Test func oauthLogoutRevokesAccessThenRefreshWithTheClientId() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .oauth(try Self.ending(refresh: .issued(RefreshToken("refresh-1")))))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .ended)
        #expect(
            sender.sessionEndings == [
                try Self.revocation(of: "access-1", hint: "access_token"), try Self.revocation(of: "refresh-1", hint: "refresh_token"),
            ])
    }

    /// An OAuth session the server issued no refresh token for is ended by one revocation of the access token.
    @Test func oauthLogoutWithoutRefreshTokenRevokesOnlyAccess() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.oauthRevoke, .value(EmptyResponse()), times: 2)
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .oauth(try Self.ending(refresh: .notIssued)))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .ended)
        #expect(sender.sessionEndings == [try Self.revocation(of: "access-1", hint: "access_token")])
    }

    /// Metadata that declared no revocation endpoint (a non-conforming server: the spec requires the field) leaves
    /// only `POST /logout` under the access token; nothing is revoked.
    @Test func oauthLogoutWithoutRevocationEndpointFallsBackToLogout() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.logout, .value(JSONObject()))
        let record = PendingLogoutRecord(
            homeserver: Self.homeserver,
            session: .oauth(try Self.ending(refresh: .issued(RefreshToken("refresh-1")), revocation: .undeclared)))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .ended)
        #expect(sender.sessionEndings == [.logout(with: "access-1", of: Self.homeserver)])
    }

    /// A definitive 4xx to the access token's revocation, 401 (`invalid_client`: a revocation endpoint answers 200
    /// for a dead token) included, ends the attempt as `refused` with that status: the refresh token is not sent.
    @Test(arguments: [400, 401])
    func oauthRevokeRefusedStopsAndReportsRefused(status: Int) async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.oauthRevoke, .failure(.rejected(.oauth(.invalidClient), status: status)))
        sender.script(.oauthRevoke, .value(EmptyResponse()))
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .oauth(try Self.ending(refresh: .issued(RefreshToken("refresh-1")))))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .refused(status: status))
        #expect(sender.sessionEndings == [try Self.revocation(of: "access-1", hint: "access_token")])
    }

    /// A transient failure of the refresh token's revocation, after the access token's succeeded, is reported as
    /// `failed` with that failure, for the journal's retry policy.
    @Test func oauthRefreshRevokeTransientFailureIsReportedFailed() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.oauthRevoke, .value(EmptyResponse()))
        sender.script(.oauthRevoke, .failure(.serverUnavailable(status: 503)))
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .oauth(try Self.ending(refresh: .issued(RefreshToken("refresh-1")))))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .failed(.serverUnavailable(status: 503)))
        #expect(sender.sessionEndings.count == 2)
    }

    /// A legacy session is ended as before the revoker was shared: one `POST /logout` under its own token, and a
    /// 401 `M_UNKNOWN_TOKEN` without `soft_logout` (the token is unknown: the device is gone) counts as ended.
    @Test(arguments: [LegacyAnswer.success, .deadToken])
    func legacyLogoutSendsOneLogoutUnderItsOwnToken(answer scripted: LegacyAnswer) async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.logout, scripted.answer)
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .legacy(AccessToken("legacy-1")))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .ended)
        #expect(sender.sessionEndings == [.logout(with: "legacy-1", of: Self.homeserver)])
    }

    /// A legacy `POST /logout` refused with another 4xx is `refused` with that status.
    @Test func legacyLogoutRefusedReportsRefused() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.logout, .failure(.rejected(.forbidden, status: 403)))
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .legacy(AccessToken("legacy-1")))

        // Act
        let answer = await ServerLogoutRequest(sender: sender).end(record, trace: .random())

        // Assert
        #expect(answer == .refused(status: 403))
    }

    /// `401 M_UNKNOWN_TOKEN` with `soft_logout: true` says the token is merely invalid and the device is still listed:
    /// the answer is `expired`, never `ended`. A 401 that says neither (no Matrix body, `M_UNKNOWN`) is a refusal.
    @Test func aSoftLogoutIsExpiredAndAnUnexplained401IsRefused() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.logout, .failure(.rejected(.unknownToken(.soft), status: 401)))
        sender.script(.logout, .failure(.rejected(.noMatrixBody, status: 401)))
        sender.script(.logout, .failure(.rejected(.unauthorized, status: 401)))
        let record = PendingLogoutRecord(homeserver: Self.homeserver, session: .legacy(AccessToken("legacy-1")))
        let request = ServerLogoutRequest(sender: sender)

        // Act
        let soft = await request.end(record, trace: .random())
        let bodiless = await request.end(record, trace: .random())
        let unknown = await request.end(record, trace: .random())

        // Assert
        #expect(soft == .expired)
        #expect(bodiless == .refused(status: 401))
        #expect(unknown == .refused(status: 401))
    }

    /// Renewal sends `POST /refresh` anonymously with the session's refresh token and keeps the old refresh token when
    /// the answer names none; a session without a refresh token, or an OAuth one, cannot be renewed and sends nothing;
    /// a refused refresh token is `refused` and a 503 `failed`.
    @Test func renewalRefreshesALegacySessionAndOnlyThat() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.refresh, .value(RefreshResponse(accessToken: AccessToken("access-2"))))
        sender.script(.refresh, .failure(.rejected(.unknownToken(.hard), status: 401)))
        sender.script(.refresh, .failure(.serverUnavailable(status: 503)))
        let request = ServerLogoutRequest(sender: sender)
        let refreshable = EndableSession.legacy(AccessToken("access-1"), refresh: .issued(RefreshToken("refresh-1")))
        let options = SendOptions(priority: .userInitiated, trace: .random())

        // Act
        let renewed = await request.renew(refreshable, at: Self.homeserver, options: options)
        let refused = await request.renew(refreshable, at: Self.homeserver, options: options)
        let failed = await request.renew(refreshable, at: Self.homeserver, options: options)
        let without = await request.renew(.legacy(AccessToken("access-1")), at: Self.homeserver, options: options)
        let oauth = await request.renew(.oauth(try Self.ending(refresh: .issued(RefreshToken("refresh-1")))), at: Self.homeserver, options: options)

        // Assert
        #expect(renewed == .renewed(.legacy(AccessToken("access-2"), refresh: .issued(RefreshToken("refresh-1")))))
        #expect(refused == .refused(status: 401))
        #expect(failed == .failed(.serverUnavailable(status: 503)))
        #expect(without == .impossible)
        #expect(oauth == .impossible)
        #expect(sender.requests(.refresh).count == 3)
        #expect(sender.requests(.refresh).allSatisfy { $0.scope == .anonymous(Self.homeserver) && $0.text == #"{"refresh_token":"refresh-1"}"# })
    }

    /// The homeserver of the tests.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// The persisted revocation endpoint.
    private static func revocationEndpoint() throws -> EndpointURL {
        try EndpointURL("https://auth.example.org/oauth2/revoke")
    }

    /// An ending of an OAuth session of client `client-1` with access token `access-1` and `refresh`, whose
    /// metadata declared the revocation endpoint or not as `revocation` says.
    private static func ending(refresh: RefreshTokenGrant, revocation: RevocationDeclaration = .declared) throws -> OAuthEnding {
        let endpoint: EndpointURL? =
            switch revocation {
            case .declared: try revocationEndpoint()
            case .undeclared: nil
            }
        let session = OAuthSession(
            issuer: "https://auth.example.org/", clientId: "client-1", tokenEndpoint: try EndpointURL("https://auth.example.org/oauth2/token"),
            revocationEndpoint: endpoint)
        return OAuthEnding(session: session, access: AccessToken("access-1"), refresh: refresh)
    }

    /// The revocation of `token` the tests expect: client `client-1`, the persisted endpoint, anonymous.
    private static func revocation(of token: String, hint: String) throws -> RequestShape {
        .revocation(of: token, hint: hint, clientId: "client-1", at: try revocationEndpoint(), for: homeserver)
    }
}

/// Whether a session's metadata declared a revocation endpoint.
private enum RevocationDeclaration {
    /// It declared one, as the spec requires.
    case declared
    /// It declared none (a non-conforming server).
    case undeclared
}

/// How the server answers a legacy `POST /logout` that ends the session.
enum LegacyAnswer: Sendable, CaseIterable, CustomTestStringConvertible {
    /// 200.
    case success
    /// 401: the token was already dead.
    case deadToken

    /// The scripted answer.
    var answer: ScriptedAnswer {
        switch self {
        case .success: .value(JSONObject())
        case .deadToken: .failure(.rejected(.unknownToken(.hard), status: 401))
        }
    }

    /// The case name.
    var testDescription: String {
        switch self {
        case .success: "success"
        case .deadToken: "deadToken"
        }
    }
}
