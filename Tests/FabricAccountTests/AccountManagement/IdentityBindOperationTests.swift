import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricWork
import Testing

/// The `account.administrativeContact` bind takes the identity server and its token from the account's identity session
/// when its request is made (EI 1.37, `bind3PID`), never from its payload.
@Suite
struct IdentityBindOperationTests {
    /// Each refusal of the identity session ends the bind's step with its recorded code before any request: terms to
    /// accept as `M_TERMS_NOT_SIGNED`, no server chosen and a context without a session as not chosen, none wanted as off;
    /// a request failure of the session keeps its classification.
    @Test func sessionRefusalsEndTheBindWithTheirCodeAndSendNothing() async throws {
        // Arrange
        let fixture = try OperationKindFixture.make()
        let terms = IdentityTermsRequest(server: try IdentityServerURL(validating: "https://example.org"), policies: [])
        let answers: [IdentityAccessFailure] = [.termsRequired(terms), .unanswered, .disabled, .network(.connectivity(.refused))]
        let session = IdentityAccessDouble(.failure(.unanswered))
        let kind = AccountOperationKind<AdministrativeContactOperation>(
            context: OperationContext(
                sender: fixture.sender, account: fixture.context.account, user: fixture.context.user, homeserver: fixture.context.homeserver,
                facts: FixedServerFacts.legacyServer, identity: .session(session)))
        let bare = AccountOperationKind<AdministrativeContactOperation>(
            context: OperationContext(
                sender: fixture.sender, account: fixture.context.account, user: fixture.context.user, homeserver: fixture.context.homeserver,
                facts: FixedServerFacts.legacyServer))
        let payload = AccountOperationPayload(AdministrativeContactOperation.bind(try OperationKindFixture.specBinding))

        // Act
        var failures: [RemoteFailure?] = []
        for answer in answers {
            session.answer(.failure(answer))
            failures.append(await fixture.failure(of: payload, through: kind))
        }
        let withoutSession = await fixture.failure(of: payload, through: bare)

        // Assert
        #expect(
            failures == [
                .rejected(try ErrorCode("M_TERMS_NOT_SIGNED")), .rejected(try ErrorCode("app.fabric.identity_server_not_chosen")),
                .rejected(try ErrorCode("app.fabric.identity_server_off")), .classified(.connectivity),
            ])
        #expect(withoutSession == .rejected(try ErrorCode("app.fabric.identity_server_not_chosen")))
        #expect(session.credentialCalls == 4)
        #expect(fixture.sender.requests(.bind3PID).isEmpty)
    }

    /// A bind payload of an earlier build, which named the server by its host and carried a token, reads as a bind at
    /// `https://` that host; the token is dropped, and the payload Fabric writes now holds none.
    @Test func earlierBindPayloadReadsWithoutItsToken() throws {
        // Arrange
        let earlier = #"{"action":"bind","sid":"s","clientSecret":"c","idServer":"id.example.org","idAccessToken":"leaked"}"#

        // Act
        let operation = try AdministrativeContactOperation(json: try JSONDocument.parse(Array(earlier.utf8)).root)
        let written = String(decoding: operation.jsonValue().encoded(), as: UTF8.self)

        // Assert
        #expect(
            operation
                == .bind(
                    IdentityServerBinding(contact: ValidatedContact(sid: "s", clientSecret: "c"), server: try IdentityServerURL(validating: "https://id.example.org"))))
        #expect(written == "{\"action\":\"bind\",\"sid\":\"s\",\"clientSecret\":\"c\",\"idServer\":\"https://id.example.org\"}")
    }
}
