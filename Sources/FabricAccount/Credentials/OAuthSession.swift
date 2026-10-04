package import FabricAPI
package import FabricJSON
internal import FabricStore

/// Everything an OAuth session needs to refresh and revoke without a network round trip first (EI 1.5, 1.9;
/// C58): the issuer, the client registered there, and the token and revocation endpoints of the
/// authorisation-server metadata persisted at sign-in.
///
/// Sealed into `credentials.oauth_session` as JSON, so an offline launch refreshes from the stored endpoint
/// and a refresh never depends on fetching `/auth_metadata` again.
///
/// ```swift
/// let session = OAuthSession(metadata: metadata, clientId: registration.clientId)
/// let request = OAuthToken(endpoint: session.tokenEndpoint, request: OAuthTokenRequest(clientId: session.clientId, grant: .refreshToken(token)))
/// ```
package struct OAuthSession: Sendable, Equatable, JSONCodable {
    /// The authorisation server's `issuer`.
    package let issuer: String
    /// The client ID of Fabric's dynamic registration at that issuer.
    package let clientId: String
    /// The token endpoint: code exchange, device grant and refresh.
    package let tokenEndpoint: EndpointURL
    /// The revocation endpoint, when the metadata declared one (server logout of an OAuth session, EI 1.11).
    package let revocationEndpoint: EndpointURL?

    /// A session of the given parts.
    package init(issuer: String, clientId: String, tokenEndpoint: EndpointURL, revocationEndpoint: EndpointURL?) {
        self.issuer = issuer
        self.clientId = clientId
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
    }

    /// The session of a sign-in at the server described by `metadata` as `clientId`.
    package init(metadata: AuthServerMetadata, clientId: String) {
        self.init(
            issuer: metadata.issuer, clientId: clientId, tokenEndpoint: metadata.tokenEndpoint,
            revocationEndpoint: metadata.revocationEndpoint)
    }

    /// Decodes the persisted object.
    package init(json: JSONView) throws(JSONDecodingError) {
        issuer = try json.decode(String.self, at: "issuer")
        clientId = try json.decode(String.self, at: "client_id")
        tokenEndpoint = try json.decode(EndpointURL.self, at: "token_endpoint")
        revocationEndpoint = try json.decodeOptional(EndpointURL.self, at: "revocation_endpoint")
    }

    /// Encodes the persisted object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "issuer", value: .string(issuer)),
                JSONObject.Member(key: "client_id", value: .string(clientId)),
                JSONObject.Member(key: "token_endpoint", value: tokenEndpoint.jsonValue()),
                revocationEndpoint.map { JSONObject.Member(key: "revocation_endpoint", value: $0.jsonValue()) },
            ], extensions: JSONObject())
    }

    /// The bytes sealed into `credentials.oauth_session`.
    var sealedForm: [UInt8] {
        jsonValue().encoded()
    }

    /// The session from the bytes of `credentials.oauth_session`; bytes that do not decode are `corruptRow`.
    static func unsealed(_ bytes: [UInt8]) throws(StoreFailure) -> OAuthSession {
        do {
            return try OAuthSession(json: try JSONDocument.parse(bytes).root)
        } catch {
            throw .corruptRow(RowLocation(module: .account, column: "oauth_session", defect: .outOfRange))
        }
    }
}

/// Which authentication API issued an account's tokens, with the OAuth session when it is OAuth (EI 1.10):
/// `credentials.auth_api` and `credentials.oauth_session` decoded together, so a legacy row can never carry a
/// session and an OAuth row can never lack one.
package enum CredentialAPI: Sendable, Equatable {
    /// The legacy `/login` API; refreshes go to `POST /refresh`.
    case legacy
    /// OAuth 2.0; refreshes go to the session's token endpoint.
    case oauth(OAuthSession)

    /// The `auth_api` code.
    var code: AuthAPI {
        switch self {
        case .legacy: .legacy
        case .oauth: .oauth
        }
    }
}
