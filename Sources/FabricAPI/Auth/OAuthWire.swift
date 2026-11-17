package import FabricCore
package import FabricJSON
package import FabricProtocol

/// An OAuth error code of the authorisation, token and registration endpoints (RFC 6749 4.1.2.1 and 5.2, RFC 7591, RFC
/// 8628); the set is open.
package enum OAuthErrorCode: OpenStringEnum {
    /// `invalid_request`.
    case invalidRequest
    /// `invalid_client`.
    case invalidClient
    /// `invalid_grant`: the refresh token or code is not valid (a refresh token that was revoked or reused).
    case invalidGrant
    /// `unsupported_grant_type`.
    case unsupportedGrantType
    /// `invalid_scope`.
    case invalidScope
    /// `authorization_pending`: the user has not finished the device grant yet.
    case authorizationPending
    /// `slow_down`: poll the device grant less often.
    case slowDown
    /// `expired_token`: the device code expired.
    case expiredToken
    /// `access_denied`: the user or server denied the request.
    case accessDenied
    /// `unauthorized_client`: the client may not ask for an authorisation code this way.
    case unauthorizedClient
    /// `unsupported_response_type`: the server does not issue codes this way.
    case unsupportedResponseType
    /// `server_error`: the authorisation server met an unexpected condition (RFC 6749 4.1.2.1).
    case serverError
    /// `temporarily_unavailable`: the authorisation server is overloaded or under maintenance (RFC 6749 4.1.2.1).
    case temporarilyUnavailable
    /// A code this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [OAuthErrorCode] {
        [
            .invalidRequest, .invalidClient, .invalidGrant, .unsupportedGrantType, .invalidScope,
            .authorizationPending, .slowDown, .expiredToken, .accessDenied, .unauthorizedClient, .unsupportedResponseType,
            .serverError, .temporarilyUnavailable,
        ]
    }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .invalidRequest: "invalid_request"
        case .invalidClient: "invalid_client"
        case .invalidGrant: "invalid_grant"
        case .unsupportedGrantType: "unsupported_grant_type"
        case .invalidScope: "invalid_scope"
        case .authorizationPending: "authorization_pending"
        case .slowDown: "slow_down"
        case .expiredToken: "expired_token"
        case .accessDenied: "access_denied"
        case .unauthorizedClient: "unauthorized_client"
        case .unsupportedResponseType: "unsupported_response_type"
        case .serverError: "server_error"
        case .temporarilyUnavailable: "temporarily_unavailable"
        case .unknown(let value): value
        }
    }
}

/// The error body of an OAuth endpoint: `{"error": ..., "error_description": ...}`.
package struct OAuthErrorBody: JSONCodable, Sendable, Equatable {
    /// The error code.
    package let error: OAuthErrorCode
    /// The human-readable description, when present; server text, never shown raw.
    package let description: ServerMessage?
    /// Members other than `error` and `error_description`.
    package let extensions: JSONObject

    /// A body.
    package init(error: OAuthErrorCode, description: ServerMessage? = nil, extensions: JSONObject = JSONObject()) {
        self.error = error
        self.description = description
        self.extensions = extensions
    }

    /// Decodes the object; a body without `error` fails.
    package init(json: JSONView) throws(JSONDecodingError) {
        error = try json.decode(OAuthErrorCode.self, at: "error")
        description = try json.decodeOptional(ServerMessage.self, at: "error_description")
        extensions = try json.unmodelledMembers(except: ["error", "error_description"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "error", value: error.jsonValue()),
                description.map { JSONObject.Member(key: "error_description", value: $0.jsonValue()) },
            ], extensions: extensions)
    }
}

/// The client metadata sent in dynamic registration (RFC 7591; ES 1.2.4): constant per build identity.
package struct OAuthClientMetadata: JSONCodable, Sendable, Equatable {
    /// `application_type`: `native` for an app with a custom-scheme redirect.
    package let applicationType: String
    /// `client_name`.
    package let clientName: String
    /// `client_uri`: the home page whose host is the reverse of the redirect scheme.
    package let clientURI: String
    /// `redirect_uris`.
    package let redirectURIs: [String]
    /// `response_types`.
    package let responseTypes: [String]
    /// `grant_types`.
    package let grantTypes: [String]
    /// `token_endpoint_auth_method`: `none`, because a native client has no secret.
    package let tokenEndpointAuthMethod: String
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// Metadata of the given members.
    package init(
        applicationType: String, clientName: String, clientURI: String, redirectURIs: [String],
        responseTypes: [String], grantTypes: [String], tokenEndpointAuthMethod: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.applicationType = applicationType
        self.clientName = clientName
        self.clientURI = clientURI
        self.redirectURIs = redirectURIs
        self.responseTypes = responseTypes
        self.grantTypes = grantTypes
        self.tokenEndpointAuthMethod = tokenEndpointAuthMethod
        self.extensions = extensions
    }

    /// Fabric's client metadata for `channel`: the redirect scheme is the channel's bundle identifier, which
    /// every channel prefixes with `app.fabric.mac`, the reverse DNS of the `client_uri` host, as the spec
    /// and tuwunel require (E13).
    package static func fabric(channel: Channel) -> OAuthClientMetadata {
        OAuthClientMetadata(
            applicationType: "native", clientName: "Fabric", clientURI: "https://mac.fabric.app",
            redirectURIs: [OAuthRedirect.oauthCallback(channel: channel)], responseTypes: ["code"],
            grantTypes: [
                OAuthGrantTypeName.authorizationCode, OAuthGrantTypeName.refreshToken, OAuthGrantTypeName.deviceCode,
            ], tokenEndpointAuthMethod: "none")
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        applicationType = try json.decode(String.self, at: "application_type")
        clientName = try json.decode(String.self, at: "client_name")
        clientURI = try json.decode(String.self, at: "client_uri")
        redirectURIs = try json.decode([String].self, at: "redirect_uris")
        responseTypes = try json.decode([String].self, at: "response_types")
        grantTypes = try json.decode([String].self, at: "grant_types")
        tokenEndpointAuthMethod = try json.decode(String.self, at: "token_endpoint_auth_method")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "application_type", value: .string(applicationType)),
                JSONObject.Member(key: "client_name", value: .string(clientName)),
                JSONObject.Member(key: "client_uri", value: .string(clientURI)),
                JSONObject.Member(key: "redirect_uris", value: redirectURIs.jsonValue()),
                JSONObject.Member(key: "response_types", value: responseTypes.jsonValue()),
                JSONObject.Member(key: "grant_types", value: grantTypes.jsonValue()),
                JSONObject.Member(key: "token_endpoint_auth_method", value: .string(tokenEndpointAuthMethod)),
            ], extensions: extensions)
    }

    /// The keys this model reads.
    private static let modelledKeys: Set<JSONKey> = [
        "application_type", "client_name", "client_uri", "redirect_uris", "response_types", "grant_types",
        "token_endpoint_auth_method",
    ]
}

/// The redirect URIs of the channels: one custom scheme, the bundle identifier, for OAuth and SSO alike; each SSO
/// attempt adds its own identifier to the SSO callback.
package enum OAuthRedirect {
    /// `<bundle id>:/oauth/callback`.
    package static func oauthCallback(channel: Channel) -> String {
        "\(channel.bundleIdentifier):/oauth/callback"
    }

    /// `<bundle id>:/sso/callback`: the path every legacy SSO callback must come back to, without the attempt's
    /// query.
    package static func ssoCallback(channel: Channel) -> String {
        "\(channel.bundleIdentifier):/sso/callback"
    }

    /// `<bundle id>:/sso/callback?attempt=<id>`: the `redirectUrl` of one legacy SSO attempt, whose single-use
    /// identifier the callback must carry back (sso_login.md, security consideration 2); the server adds
    /// `loginToken` to its query.
    package static func ssoCallback(channel: Channel, attempt: SSOAttemptIdentifier) -> String {
        "\(ssoCallback(channel: channel))?\(SSOCallbackQuery.attempt)=\(attempt.text)"
    }
}

/// The query item names of a legacy SSO callback, shared by the redirect that sets them and the reader that checks
/// them.
package enum SSOCallbackQuery {
    /// The item carrying the attempt's identifier, which Fabric puts in its `redirectUrl`.
    package static let attempt = "attempt"
    /// The item the server adds with the token for `POST /login` (`m.login.token`).
    package static let loginToken = "loginToken"
}

/// What dynamic registration answers: the client ID to use in every later request.
package struct OAuthClientRegistration: JSONCodable, Sendable, Equatable {
    /// The client ID.
    package let clientId: String
    /// A client secret, when the server issues one (it does not for `token_endpoint_auth_method: none`).
    package let clientSecret: OAuthClientSecret?
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// A registration.
    package init(clientId: String, clientSecret: OAuthClientSecret? = nil, extensions: JSONObject = JSONObject()) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        clientId = try json.decode(String.self, at: "client_id")
        clientSecret = try json.decodeOptional(OAuthClientSecret.self, at: "client_secret")
        extensions = try json.unmodelledMembers(except: ["client_id", "client_secret"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "client_id", value: .string(clientId)),
                clientSecret.map { JSONObject.Member(key: "client_secret", value: $0.jsonValue()) },
            ], extensions: extensions)
    }
}

/// The token endpoint's success answer.
package struct OAuthTokenResponse: JSONCodable, Sendable, Equatable {
    /// The access token.
    package let accessToken: AccessToken
    /// The token type (`Bearer`).
    package let tokenType: String
    /// The lifetime in seconds, when the server states one.
    package let expiresIn: Int64?
    /// The refresh token, when the grant issues one.
    package let refreshToken: RefreshToken?
    /// The granted scope, when it differs from the requested one.
    package let scope: String?
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// A response.
    package init(
        accessToken: AccessToken, tokenType: String, expiresIn: Int64? = nil, refreshToken: RefreshToken? = nil,
        scope: String? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.accessToken = accessToken
        self.tokenType = tokenType
        self.expiresIn = expiresIn
        self.refreshToken = refreshToken
        self.scope = scope
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        accessToken = try json.decode(AccessToken.self, at: "access_token")
        tokenType = try json.decode(String.self, at: "token_type")
        expiresIn = try json.decodeOptional(Int64.self, at: "expires_in").map(WireNumber.integer)
        refreshToken = try json.decodeOptional(RefreshToken.self, at: "refresh_token")
        scope = try json.decodeOptional(String.self, at: "scope")
        extensions = try json.unmodelledMembers(except: ["access_token", "token_type", "expires_in", "refresh_token", "scope"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "access_token", value: accessToken.jsonValue()),
                JSONObject.Member(key: "token_type", value: .string(tokenType)),
                expiresIn.map { JSONObject.Member(key: "expires_in", value: $0.jsonValue()) },
                refreshToken.map { JSONObject.Member(key: "refresh_token", value: $0.jsonValue()) },
                scope.map { JSONObject.Member(key: "scope", value: .string($0)) },
            ], extensions: extensions)
    }
}
