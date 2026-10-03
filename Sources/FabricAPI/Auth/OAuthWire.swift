package import FabricCore
package import FabricJSON
package import FabricProtocol

/// An OAuth error code of the token and registration endpoints (RFC 6749, RFC 7591, RFC 8628); the set is
/// open.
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
    /// A code this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [OAuthErrorCode] {
        [
            .invalidRequest, .invalidClient, .invalidGrant, .unsupportedGrantType, .invalidScope,
            .authorizationPending, .slowDown, .expiredToken, .accessDenied,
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
    /// both channels prefix with `app.fabric.mac`, the reverse DNS of the `client_uri` host, as the spec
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

/// The redirect URIs of the channels: one custom scheme, the bundle identifier, for OAuth and SSO alike.
package enum OAuthRedirect {
    /// `<bundle id>:/oauth/callback`.
    package static func oauthCallback(channel: Channel) -> String {
        "\(channel.bundleIdentifier):/oauth/callback"
    }

    /// `<bundle id>:/sso/callback`.
    package static func ssoCallback(channel: Channel) -> String {
        "\(channel.bundleIdentifier):/sso/callback"
    }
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
        expiresIn = try json.decodeOptional(Int64.self, at: "expires_in")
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

/// A device authorisation request body (RFC 8628): the client and the scope it asks for.
package struct DeviceAuthorizationRequest: Sendable, Hashable {
    /// The client ID.
    package let clientId: String
    /// The scope, as for the authorisation code grant.
    package let scope: String

    /// A request.
    package init(clientId: String, scope: String) {
        self.clientId = clientId
        self.scope = scope
    }

    /// The `application/x-www-form-urlencoded` body.
    package var form: FormBody {
        FormBody(fields: [QueryItem(name: "client_id", value: clientId), QueryItem(name: "scope", value: scope)])
    }
}

/// The device authorisation endpoint's answer: what to show the user and how to poll.
package struct DeviceAuthorizationResponse: JSONCodable, Sendable, Equatable {
    /// The device code to poll with.
    package let deviceCode: DeviceCode
    /// The short code the user types.
    package let userCode: String
    /// Where the user goes.
    package let verificationURI: String
    /// The same with the user code embedded, for a QR image.
    package let verificationURIComplete: String?
    /// Seconds until the device code expires.
    package let expiresIn: Int64
    /// The polling interval in seconds, when the server states one (5 by default).
    package let interval: Int64?
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// A response.
    package init(
        deviceCode: DeviceCode, userCode: String, verificationURI: String, verificationURIComplete: String? = nil,
        expiresIn: Int64, interval: Int64? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.verificationURIComplete = verificationURIComplete
        self.expiresIn = expiresIn
        self.interval = interval
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        deviceCode = try json.decode(DeviceCode.self, at: "device_code")
        userCode = try json.decode(String.self, at: "user_code")
        verificationURI = try json.decode(String.self, at: "verification_uri")
        verificationURIComplete = try json.decodeOptional(String.self, at: "verification_uri_complete")
        expiresIn = try json.decode(Int64.self, at: "expires_in")
        interval = try json.decodeOptional(Int64.self, at: "interval")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "device_code", value: deviceCode.jsonValue()),
                JSONObject.Member(key: "user_code", value: .string(userCode)),
                JSONObject.Member(key: "verification_uri", value: .string(verificationURI)),
                verificationURIComplete.map { JSONObject.Member(key: "verification_uri_complete", value: .string($0)) },
                JSONObject.Member(key: "expires_in", value: expiresIn.jsonValue()),
                interval.map { JSONObject.Member(key: "interval", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads.
    private static let modelledKeys: Set<JSONKey> = [
        "device_code", "user_code", "verification_uri", "verification_uri_complete", "expires_in", "interval",
    ]
}

/// A device code (RFC 8628): a secret that only the polling client holds. Unloggable.
package struct DeviceCode: JSONCodable, Sendable, Equatable, CustomReflectable {
    /// The code text.
    private let text: String

    /// Wraps a code received from the server.
    package init(_ text: String) {
        self.text = text
    }

    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        text = try json.string()
    }

    /// Encodes the code text, for the round trip of spec examples.
    package func jsonValue() -> JSONValue {
        .string(text)
    }

    /// The code for the token request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An authorisation code from the redirect (RFC 6749): single use, secret until exchanged. Unloggable.
package struct AuthorizationCode: Sendable, Equatable, CustomReflectable {
    /// The code text.
    private let text: String

    /// Wraps a code received in a callback.
    package init(_ text: String) {
        self.text = text
    }

    /// The code for the token request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The `state` of one authorisation attempt: 32 URL-safe characters, compared with the callback's.
package struct OAuthState: Sendable, Hashable {
    /// The state text.
    package let text: String

    /// Wraps a state.
    package init(_ text: String) {
        self.text = text
    }
}

/// A PKCE code verifier (RFC 7636): 64 URL-safe characters, secret until the code exchange. Unloggable.
package struct PKCEVerifier: Sendable, Equatable, CustomReflectable {
    /// The verifier text.
    private let text: String

    /// Wraps a verifier of 43 to 128 unreserved characters, or fails.
    package init?(_ text: String) {
        guard (43...128).contains(text.utf8.count), text.utf8.allSatisfy(Self.isUnreserved) else {
            return nil
        }
        self.text = text
    }

    /// The S256 challenge: the unpadded URL-safe base64 of the SHA-256 of the verifier.
    package var challenge: String {
        Base64URLText.encode(Sha256.hash(Array(text.utf8)))
    }

    /// The verifier for the token request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// A character RFC 7636 allows: `A-Z a-z 0-9 - . _ ~`.
    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || [UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~")].contains(byte)
    }
}
