import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Testing

/// Requests to an identity server through the production coordinator (ES 1.2.8, 1.3.7; identity-service-api.md
/// "Authentication"): they go to the identity server's base URL only, carry its own token as a bearer header and
/// never the homeserver's, and its rejections never reach the homeserver's credential recovery.
struct IdentityScopeTests {
    /// An authenticated identity request goes to `https://id.example.org/_matrix/identity/v2/...` with
    /// `Authorization: Bearer <identity token>`, no `access_token` query and no read of the homeserver's
    /// credentials; a request that needs no token goes without `Authorization`.
    @Test func identityScopeSendsBearerOnlyAndNeverTheHomeserverToken() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let server = try IdentityServerURL(validating: "https://id.example.org/")
        let withToken = RequestScope.identityServer(
            IdentityServerScope(requester: .account(fixture.account), server: server, credential: .token(IdentityAccessToken("id-token"))))
        let anonymous = RequestScope.identityServer(IdentityServerScope(requester: .account(fixture.account), server: server, credential: .anonymous))
        async let details = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(IdentityGetHashDetails(), scope: withToken, options: ReadOptions(base: fixture.options()))
        }
        let detailsExchange = await fixture.transport.next()
        detailsExchange.respond(status: 200, body: #"{"lookup_pepper":"matrixrocks","algorithms":["sha256"]}"#)
        _ = await details

        // Act
        async let ping = outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(IdentityPingV2(), scope: anonymous, options: ReadOptions(base: fixture.options()))
        }
        let pingExchange = await fixture.transport.next()
        pingExchange.respond(status: 200, body: "{}")
        let pinged = await ping

        // Assert
        #expect(detailsExchange.request.url.absoluteString == "https://id.example.org/_matrix/identity/v2/hash_details")
        #expect(detailsExchange.request.authorization == .identityBearer(IdentityAccessToken("id-token")))
        #expect(URLComponents(url: detailsExchange.request.url, resolvingAgainstBaseURL: false)?.queryItems == nil)
        #expect(pingExchange.request.url.absoluteString == "https://id.example.org/_matrix/identity/v2")
        #expect(pingExchange.request.authorization == RequestAuthorization.none)
        #expect(pinged.failure == nil)
        #expect(fixture.credentials.reads == 0)
    }

    /// A 401 from the identity server (`M_UNAUTHORIZED`, or no Matrix body) is the identity token's typed rejection:
    /// the homeserver's `CredentialSource` hears no rejection and nothing is resent; a 403 `M_TERMS_NOT_SIGNED` is a
    /// typed rejection the identity session answers with the terms flow.
    @Test func identityRejectionsNeverReachTheHomeserverCredentials() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let scope = RequestScope.identityServer(
            IdentityServerScope(
                requester: .account(fixture.account), server: try IdentityServerURL(validating: "https://id.example.org"),
                credential: .token(IdentityAccessToken("stale"))))
        func answer(status: Int, body: String) async -> NetworkFailure? {
            async let read = outcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(IdentityGetAccount(), scope: scope, options: ReadOptions(base: fixture.options()))
            }
            await fixture.transport.next().respond(status: status, body: body)
            return await read.failure
        }

        // Act
        let unauthorized = await answer(status: 401, body: #"{"errcode":"M_UNAUTHORIZED","error":"Unrecognised access token"}"#)
        let bare = await answer(status: 401, body: "")
        let unknownToken = await answer(status: 401, body: #"{"errcode":"M_UNKNOWN_TOKEN"}"#)
        let terms = await answer(status: 403, body: #"{"errcode":"M_TERMS_NOT_SIGNED","error":"Please accept our updated terms"}"#)

        // Assert
        #expect(unauthorized == .authentication(.identityTokenRejected))
        #expect(bare == .authentication(.identityTokenRejected))
        #expect(unknownToken == .authentication(.identityTokenRejected))
        #expect(terms == .rejected(.termsNotSigned, status: 403))
        #expect(fixture.credentials.rejections.isEmpty)
        #expect(fixture.transport.requests.count == 4)
    }

    /// An identity endpoint in a homeserver scope, a homeserver endpoint in an identity scope, and an identity request
    /// that needs the identity token in a scope without one fail before anything is sent.
    @Test func misroutedRequestsNeverLeave() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let server = try IdentityServerURL(validating: "https://id.example.org")
        let identity = RequestScope.identityServer(
            IdentityServerScope(requester: .account(fixture.account), server: server, credential: .token(IdentityAccessToken("id-token"))))
        let anonymous = RequestScope.identityServer(IdentityServerScope(requester: .account(fixture.account), server: server, credential: .anonymous))
        let signIn = RequestScope.anonymous(try HomeserverURL(validating: "https://example.org"))

        // Act
        let identityAtHomeserver = await outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(IdentityGetHashDetails(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))
        }
        let identityAnonymously = await outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(
                IdentityPingV2(), scope: signIn, options: ReadOptions(base: fixture.options()))
        }
        let homeserverAtIdentity = await outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(GetCapabilities(), scope: identity, options: ReadOptions(base: fixture.options()))
        }
        let tokenMissing = await outcome { () throws(NetworkFailure) in
            try await fixture.coordinator.read(IdentityGetAccount(), scope: anonymous, options: ReadOptions(base: fixture.options()))
        }

        // Assert
        #expect(identityAtHomeserver.failure == .localFault(.misroutedRequest))
        #expect(identityAnonymously.failure == .localFault(.misroutedRequest))
        #expect(homeserverAtIdentity.failure == .localFault(.misroutedRequest))
        #expect(tokenMissing.failure == .localFault(.missingIdentityToken))
        #expect(fixture.transport.requests.isEmpty)
        #expect(fixture.credentials.reads == 0)
    }
}
