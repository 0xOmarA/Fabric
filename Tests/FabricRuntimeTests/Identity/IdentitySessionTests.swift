import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import Testing

/// The account's identity session over a real store and an identity server double (EI 1.37; identity-service-api.md
/// "Authentication", "Terms of service"; client-server-api "Identity server account data"; owner decision 8).
@Suite(.scratchDirectory)
struct IdentitySessionTests {
    /// The identity server `m.identity_server` names receives the requests; before the account data is known, while
    /// the user has not answered and once the user chose none, nothing is sent anywhere and the typed refusal says
    /// why; the session never writes a choice on its own.
    @Test func identitySelectionFollowsAccountData() async throws {
        // Arrange
        let unknown = try await IdentitySessionUnit.make(streaming: false)
        let unit = try await IdentitySessionUnit.make()

        // Act
        let beforeSync = await Self.failure { () async throws(IdentityAccessFailure) in
            _ = try await unknown.session.credentials(interaction: .none, trace: TraceID.random())
        }
        let unanswered = await Self.failure { () async throws(IdentityAccessFailure) in
            _ = try await unit.session.credentials(interaction: .none, trace: TraceID.random())
        }
        let editsWhileUnanswered = try await unit.pendingEdits()
        try await unit.setGlobal("m.identity_server", content: #"{"base_url":null}"#)
        let disabled = await Self.failure { () async throws(IdentityAccessFailure) in
            _ = try await unit.session.credentials(interaction: .none, trace: TraceID.random())
        }
        let requestsBeforeChoice = unknown.server.requests.count + unit.server.requests.count
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let credentials = try await unit.session.credentials(interaction: .none, trace: TraceID.random())

        // Assert
        #expect(beforeSync == .notYetKnown)
        #expect(unanswered == .unanswered)
        #expect(disabled == .disabled)
        #expect(requestsBeforeChoice == 0)
        #expect(editsWhileUnanswered == 0)
        #expect(credentials.server == (try IdentityServerURL(validating: "https://id.example.org")))
        #expect(credentials.idServer == "id.example.org")
        #expect(Set(unit.server.requests.map(\.server)) == ["homeserver", "https://id.example.org"])
    }

    /// The first identity call is preceded by the user's OpenID token from the homeserver, exchanged with exactly that
    /// body at `/account/register`; later calls carry the issued token; a new session over the same store reuses it once
    /// `GET /account` answers, and a token the server no longer knows leads to one new registration.
    @Test func identityTokenComesFromTheOpenIdExchange() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let server = "https://id.example.org"

        // Act
        let first = try await unit.session.credentials(interaction: .none, trace: TraceID.random())
        _ = try await unit.session.send(IdentityGetHashDetails(), interaction: .none, trace: TraceID.random())
        let restarted = unit.restarted()
        let reused = try await restarted.session.credentials(interaction: .none, trace: TraceID.random())
        unit.server.forgetTokens(at: server)
        let again = unit.restarted()
        let replaced = try await again.session.credentials(interaction: .none, trace: TraceID.random())
        let stored = try await unit.token(at: server)

        // Assert
        let openId = try #require(unit.server.requests.first)
        let register = try #require(unit.server.requests.first { $0.operation == .identityRegisterAccount })
        #expect(openId.line == "POST /_matrix/client/v3/user/%40me%3Afabric.test/openid/request_token")
        #expect(register.credential == .anonymous)
        #expect(register.body == #"{"access_token":"openid-1","token_type":"Bearer","matrix_server_name":"fabric.test","expires_in":3600}"#)
        #expect(first.token == IdentityAccessToken("id-token-1"))
        #expect(unit.server.requests.first { $0.operation == .identityGetHashDetails }?.credential == .token(IdentityAccessToken("id-token-1")))
        #expect(reused.token == IdentityAccessToken("id-token-1"))
        #expect(replaced.token == IdentityAccessToken("id-token-2"))
        #expect(stored == .token(IdentityAccessToken("id-token-2")))
        #expect(
            unit.server.lines(at: server) == [
                "POST /_matrix/identity/v2/account/register", "GET /_matrix/identity/v2/hash_details", "GET /_matrix/identity/v2/account",
                "GET /_matrix/identity/v2/account", "POST /_matrix/identity/v2/account/register",
            ])
        #expect(unit.server.homeserverLines.filter { $0.hasSuffix("/openid/request_token") }.count == 2)
    }

    /// A server whose two policies include one already in `m.accepted_terms` answers 403 `M_TERMS_NOT_SIGNED`: the user
    /// is asked only for the missing one, in their language; accepting posts its URL, queues `m.accepted_terms` with
    /// both, and the request is sent again and answered.
    @Test func termsNotSignedAsksOnlyForMissingPoliciesThenAppendsAcceptedTerms() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        let server = "https://id.example.org"
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        try await unit.setGlobal("m.accepted_terms", content: "{\"accepted\":[\"https://id.example.org/privacy-en\"]}")
        unit.server.offer(Self.policies, at: server)
        unit.server.preAccept(["https://id.example.org/privacy-en"], at: server)
        let presenter = RecordingTermsPresenter(.accept)

        // Act
        let details = try await unit.session.send(IdentityGetHashDetails(), interaction: .user(presenter), trace: TraceID.random())
        let accepted = try await unit.accepted()

        // Assert
        #expect(details.lookupPepper == "matrixrocks")
        #expect(presenter.asked.map { $0.policies.map(\.url) } == [["https://id.example.org/terms-fr"]])
        #expect(presenter.asked.first?.policies.first?.language == "fr")
        #expect(unit.server.accepted(at: server) == ["https://id.example.org/privacy-en", "https://id.example.org/terms-fr"])
        #expect(accepted == ["https://id.example.org/privacy-en", "https://id.example.org/terms-fr"])
        #expect(
            unit.server.lines(at: server).suffix(4) == [
                "GET /_matrix/identity/v2/hash_details", "GET /_matrix/identity/v2/terms", "POST /_matrix/identity/v2/terms",
                "GET /_matrix/identity/v2/hash_details",
            ])
    }

    /// Declining the terms ends the call with the typed failure and posts nothing; a call with nobody at hand ends with
    /// the request the user must answer from a surface, and asks no one.
    @Test func declinedOrUnaskedTermsPostNothing() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        let server = "https://id.example.org"
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        unit.server.offer(Self.policies, at: server)
        let presenter = RecordingTermsPresenter(.decline)

        // Act
        let declined = await Self.failure { () async throws(IdentityAccessFailure) in
            _ = try await unit.session.send(IdentityGetHashDetails(), interaction: .user(presenter), trace: TraceID.random())
        }
        let unasked = await Self.failure { () async throws(IdentityAccessFailure) in
            _ = try await unit.session.send(IdentityGetHashDetails(), interaction: .none, trace: TraceID.random())
        }
        let edits = try await unit.pendingEdits()

        // Assert
        #expect(declined == .termsDeclined)
        guard case .termsRequired(let request) = unasked else {
            Issue.record("expected the terms request, got \(String(describing: unasked))")
            return
        }
        #expect(request.policies.map(\.url) == ["https://id.example.org/privacy-fr", "https://id.example.org/terms-fr"])
        #expect(presenter.asked.count == 1)
        #expect(!unit.server.lines(at: server).contains("POST /_matrix/identity/v2/terms"))
        #expect(unit.server.accepted(at: server).isEmpty)
        #expect(edits == 0)
    }

    /// Moving `m.identity_server` to another server mid-session sends the next request there and logs out the old
    /// token first; choosing none logs out the remaining one and sends nothing else.
    @Test func changeOfIdentityServerLogsOutTheOldToken() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://one.example.org\"}")
        _ = try await unit.session.credentials(interaction: .none, trace: TraceID.random())

        // Act
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://two.example.org\"}")
        let moved = try await unit.session.credentials(interaction: .none, trace: TraceID.random())
        let oneLiveAfterMove = unit.server.liveTokens(at: "https://one.example.org")
        let oneTokenAfterMove = try await unit.token(at: "https://one.example.org")
        try await unit.setGlobal("m.identity_server", content: #"{"base_url":null}"#)
        let off = await Self.failure { () async throws(IdentityAccessFailure) in
            _ = try await unit.session.credentials(interaction: .none, trace: TraceID.random())
        }
        let oneToken = try await unit.token(at: "https://one.example.org")
        let twoToken = try await unit.token(at: "https://two.example.org")

        // Assert
        #expect(moved.server == (try IdentityServerURL(validating: "https://two.example.org")))
        #expect(oneLiveAfterMove.isEmpty)
        #expect(oneTokenAfterMove == .none)
        #expect(off == .disabled)
        #expect(unit.server.lines(at: "https://one.example.org") == ["POST /_matrix/identity/v2/account/register", "POST /_matrix/identity/v2/account/logout"])
        #expect(unit.server.lines(at: "https://two.example.org") == ["POST /_matrix/identity/v2/account/register", "POST /_matrix/identity/v2/account/logout"])
        #expect(unit.server.liveTokens(at: "https://one.example.org").isEmpty)
        #expect(unit.server.liveTokens(at: "https://two.example.org").isEmpty)
        #expect(oneToken == .none)
        #expect(twoToken == .none)
    }

    /// The identity question names the `.well-known` recommendation while the user has not answered and makes no
    /// identity request; the answer is written as the user's `m.identity_server` choice and read back at once.
    @Test func identityQuestionRecommendsThenRecordsTheAnswer() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        unit.server.recommend("https://vector.example.org/")
        let recommended = try IdentityServerURL(validating: "https://vector.example.org")

        // Act
        let asked = try await unit.session.question(trace: TraceID.random())
        try await unit.session.answer(.use(recommended), trace: TraceID.random())
        let afterUse = try await unit.session.question(trace: TraceID.random())
        try await unit.session.answer(.dontUse, trace: TraceID.random())
        let afterDontUse = try await unit.selection()

        // Assert
        #expect(asked == .ask(recommended: .server(recommended)))
        #expect(afterUse == .answered(.server(recommended)))
        #expect(afterDontUse == .disabled)
        #expect(unit.server.homeserverLines == ["GET /.well-known/matrix/client"])
        #expect(unit.server.requests.allSatisfy { $0.server == "homeserver" })
    }

    /// A typed server is checked in order: `https` only (nothing sent for `http`), the status check alone first,
    /// then registration, then `/hash_details`; the first failing step is named, the later ones are not tried, and a
    /// server passing every step keeps its token without any account-data write. A server offering only `none` passes
    /// as unhashed (the warning comes before it is chosen); one offering neither `sha256` nor `none` is refused.
    @Test func chosenServerIsCheckedInOrder() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()

        // Act
        let plain = await unit.session.check("http://id.example.org", trace: TraceID.random())
        unit.server.fail(.identityPingV2, with: .rejected(.unrecognized, status: 404))
        let notIdentity = await unit.session.check("https://web.example.org", trace: TraceID.random())
        unit.server.fail(.identityRegisterAccount, with: .serverUnavailable(status: 503))
        let registration = await unit.session.check("https://down.example.org", trace: TraceID.random())
        unit.server.fail(.identityGetHashDetails, with: .connectivity(.refused))
        let details = await unit.session.check("https://half.example.org", trace: TraceID.random())
        let usable = await unit.session.check("https://id.example.org/", trace: TraceID.random())
        let token = try await unit.token(at: "https://id.example.org")
        unit.server.hash(["none"])
        let unhashed = await unit.session.check("https://plain.example.org", trace: TraceID.random())
        unit.server.hash(["md5"])
        let unsupported = await unit.session.check("https://odd.example.org", trace: TraceID.random())
        let edits = try await unit.pendingEdits()

        // Assert
        #expect(plain == .refused(.address(.notHTTPS)))
        #expect(notIdentity == .refused(.statusCheck(.rejected(.unrecognized, status: 404))))
        #expect(registration == .refused(.registration(.serverUnavailable(status: 503))))
        #expect(details == .refused(.hashDetails(.connectivity(.refused))))
        #expect(usable == .usable(try IdentityServerURL(validating: "https://id.example.org"), lookups: .hashed))
        #expect(unhashed == .usable(try IdentityServerURL(validating: "https://plain.example.org"), lookups: .unhashedOnly))
        #expect(unsupported == .refused(.noSupportedAlgorithm(["md5"])))
        #expect(unit.server.lines(at: "https://web.example.org") == ["GET /_matrix/identity/v2"])
        #expect(unit.server.lines(at: "https://down.example.org") == ["GET /_matrix/identity/v2", "POST /_matrix/identity/v2/account/register"])
        #expect(
            unit.server.lines(at: "https://id.example.org") == [
                "GET /_matrix/identity/v2", "POST /_matrix/identity/v2/account/register", "GET /_matrix/identity/v2/hash_details",
            ])
        #expect(!unit.server.requests.contains { $0.line.hasSuffix("/_matrix/identity/versions") })
        #expect(token == .token(IdentityAccessToken("id-token-2")))
        #expect(edits == 0)
    }

    /// Two policies, each in English and French: `privacy` and `terms`.
    private static let policies = """
        {"privacy":{"version":"1.2","en":{"name":"Privacy","url":"https://id.example.org/privacy-en"},\
        "fr":{"name":"Confidentialité","url":"https://id.example.org/privacy-fr"}},\
        "terms":{"version":"2.0","en":{"name":"Terms","url":"https://id.example.org/terms-en"},\
        "fr":{"name":"Conditions","url":"https://id.example.org/terms-fr"}}}
        """

    /// The failure `body` throws, or `nil`.
    private static func failure(_ body: () async throws(IdentityAccessFailure) -> Void) async -> IdentityAccessFailure? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}
