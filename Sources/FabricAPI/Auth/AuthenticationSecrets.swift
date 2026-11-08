package import FabricCore
package import FabricJSON
import FabricProtocol

// Every place FabricAPI reads a secret to put it on the wire is in this file, so the reveal allowlist
// (lint L5, backbone 7.3) needs exactly one entry for it: the JSON forms of the secret wrappers, the UIA
// `auth` object that carries a password, and the OAuth token request that carries a refresh token, an
// authorisation code or a PKCE verifier.

/// An access token as the token-bearing responses of login, registration and refresh carry it.
extension AccessToken: JSONDecodable, JSONEncodable {
    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(try json.string())
    }

    /// Encodes the token text, for the round trip of spec examples and persisted responses only; requests
    /// carry the token in the `Authorization` header.
    package func jsonValue() -> JSONValue {
        .string(revealForAuthorizationHeader())
    }
}

/// An identity server's token as `/account/register` answers it and as the `id_access_token` member of a homeserver
/// request carries it to the homeserver, which passes it to the identity server (bind, third-party invites).
extension IdentityAccessToken: JSONDecodable, JSONEncodable {
    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(try json.string())
    }

    /// Encodes the token text into the request body that names it.
    package func jsonValue() -> JSONValue {
        .string(revealForAuthorizationHeader())
    }
}

/// A refresh token as responses and the legacy refresh request carry it.
extension RefreshToken: JSONDecodable, JSONEncodable {
    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(try json.string())
    }

    /// Encodes the token text.
    package func jsonValue() -> JSONValue {
        .string(revealForTokenRequest())
    }
}

/// A password as login, registration and password change carry it.
extension Passphrase: JSONDecodable, JSONEncodable {
    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(try json.string())
    }

    /// Encodes the password text into a request body.
    package func jsonValue() -> JSONValue {
        .string(revealForAuthentication())
    }
}

/// A client secret as OAuth dynamic registration answers it.
extension OAuthClientSecret: JSONDecodable, JSONEncodable {
    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(try json.string())
    }

    /// Encodes the secret text.
    package func jsonValue() -> JSONValue {
        .string(revealForTokenRequest())
    }
}

/// Server text as it is re-encoded for the round trip of error bodies and persisted responses.
extension UserText: JSONEncodable {
    /// Encodes the text.
    package func jsonValue() -> JSONValue {
        .string(revealForDisplay())
    }
}

/// The `auth` object of a request that user-interactive authentication guards (`auth_data.yaml`): the
/// session, the stage being answered and what it needs.
package struct UIAAuthData: JSONCodable, Sendable, Equatable {
    /// The session of the challenge; absent only in the first attempt of a password-style flow.
    package let session: UIASessionID?
    /// The stage being answered.
    package let stage: UIAStageSubmission
    /// Members the specification does not define for the stage, kept verbatim.
    package let extensions: JSONObject

    /// An `auth` object answering `stage`.
    package init(session: UIASessionID?, stage: UIAStageSubmission, extensions: JSONObject = JSONObject()) {
        self.session = session
        self.stage = stage
        self.extensions = extensions
    }

    /// Decodes the object by its `type`; an object without a `type` answers with the session alone.
    package init(json: JSONView) throws(JSONDecodingError) {
        session = try json.decodeOptional(UIASessionID.self, at: "session")
        guard let typeText = try json.decodeOptional(String.self, at: "type") else {
            stage = .sessionOnly
            extensions = try json.unmodelledMembers(except: ["session"])
            return
        }
        switch AuthStageType(wireValue: typeText) {
        case .password:
            if let identifier = try json.decodeOptional(UserIdentifier.self, at: "identifier"),
                let password = try json.decodeOptional(Passphrase.self, at: "password")
            {
                stage = .password(identifier: identifier, password: password)
                extensions = try json.unmodelledMembers(except: ["type", "session", "identifier", "password"])
            } else {
                stage = .other(typeText)
                extensions = try json.unmodelledMembers(except: ["type", "session"])
            }
        case .registrationToken:
            if let token = try json.decodeOptional(String.self, at: "token") {
                stage = .registrationToken(token)
                extensions = try json.unmodelledMembers(except: ["type", "session", "token"])
            } else {
                stage = .other(typeText)
                extensions = try json.unmodelledMembers(except: ["type", "session"])
            }
        case .recaptcha:
            if let response = try json.decodeOptional(String.self, at: "response") {
                stage = .recaptcha(response: response)
                extensions = try json.unmodelledMembers(except: ["type", "session", "response"])
            } else {
                stage = .other(typeText)
                extensions = try json.unmodelledMembers(except: ["type", "session"])
            }
        case .emailIdentity, .msisdn:
            if let credentials = try json.decodeOptional(ThreePidCredentials.self, at: "threepid_creds") {
                stage = AuthStageType(wireValue: typeText) == .emailIdentity ? .emailIdentity(credentials) : .msisdn(credentials)
                extensions = try json.unmodelledMembers(except: ["type", "session", "threepid_creds"])
            } else {
                stage = .other(typeText)
                extensions = try json.unmodelledMembers(except: ["type", "session"])
            }
        case .terms:
            stage = .terms
            extensions = try json.unmodelledMembers(except: ["type", "session"])
        case .dummy:
            stage = .dummy
            extensions = try json.unmodelledMembers(except: ["type", "session"])
        case .oauth:
            stage = .oauth
            extensions = try json.unmodelledMembers(except: ["type", "session"])
        case .sso:
            stage = .sso
            extensions = try json.unmodelledMembers(except: ["type", "session"])
        case .unknown:
            stage = .other(typeText)
            extensions = try json.unmodelledMembers(except: ["type", "session"])
        }
    }

    /// Encodes the object: `type`, `session`, the stage's members, then the extensions.
    package func jsonValue() -> JSONValue {
        let sessionMember = session.map { JSONObject.Member(key: "session", value: $0.jsonValue()) }
        let typeMember = stage.typeText.map { JSONObject.Member(key: "type", value: .string($0)) }
        return JSONObject.assembled([typeMember, sessionMember] + stage.members, extensions: extensions)
    }
}

/// The answer to one UIA stage.
package enum UIAStageSubmission: Sendable, Equatable {
    /// `m.login.password`: who the user is and their password.
    case password(identifier: UserIdentifier, password: Passphrase)
    /// `m.login.registration_token`.
    case registrationToken(String)
    /// `m.login.recaptcha` with the response of the reCAPTCHA widget.
    case recaptcha(response: String)
    /// `m.login.email.identity` with the validated session.
    case emailIdentity(ThreePidCredentials)
    /// `m.login.msisdn` with the validated session.
    case msisdn(ThreePidCredentials)
    /// `m.login.terms`: acceptance is the submission itself.
    case terms
    /// `m.login.dummy`.
    case dummy
    /// `m.oauth`: the user approved at the account-management URL.
    case oauth
    /// `m.login.sso`: the user finished in the fallback page.
    case sso
    /// No `type`: the browser stage finished and only the session identifies the answer.
    case sessionOnly
    /// A stage type this build does not model, or a modelled one whose members were missing.
    case other(String)

    /// The `type` text, or `nil` for a session-only answer.
    var typeText: String? {
        switch self {
        case .password: AuthStageType.password.wireValue
        case .registrationToken: AuthStageType.registrationToken.wireValue
        case .recaptcha: AuthStageType.recaptcha.wireValue
        case .emailIdentity: AuthStageType.emailIdentity.wireValue
        case .msisdn: AuthStageType.msisdn.wireValue
        case .terms: AuthStageType.terms.wireValue
        case .dummy: AuthStageType.dummy.wireValue
        case .oauth: AuthStageType.oauth.wireValue
        case .sso: AuthStageType.sso.wireValue
        case .sessionOnly: nil
        case .other(let type): type
        }
    }

    /// The members the stage adds to the object.
    var members: [JSONObject.Member?] {
        switch self {
        case .password(let identifier, let password):
            [
                JSONObject.Member(key: "identifier", value: identifier.jsonValue()),
                JSONObject.Member(key: "password", value: password.jsonValue()),
            ]
        case .registrationToken(let token):
            [JSONObject.Member(key: "token", value: .string(token))]
        case .recaptcha(let response):
            [JSONObject.Member(key: "response", value: .string(response))]
        case .emailIdentity(let credentials), .msisdn(let credentials):
            [JSONObject.Member(key: "threepid_creds", value: credentials.jsonValue())]
        case .terms, .dummy, .oauth, .sso, .sessionOnly, .other:
            []
        }
    }
}

/// The validated third-party session of `m.login.email.identity` and `m.login.msisdn`.
package struct ThreePidCredentials: JSONCodable, Sendable, Hashable {
    /// The session ID the identity server returned.
    package let sid: String
    /// The client secret that was sent with the token request.
    package let clientSecret: String
    /// The identity server, when the homeserver must contact one.
    package let idServer: String?
    /// The access token for the identity server.
    package let idAccessToken: String?

    /// Credentials of a validated session.
    package init(sid: String, clientSecret: String, idServer: String? = nil, idAccessToken: String? = nil) {
        self.sid = sid
        self.clientSecret = clientSecret
        self.idServer = idServer
        self.idAccessToken = idAccessToken
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        sid = try json.decode(String.self, at: "sid")
        clientSecret = try json.decode(String.self, at: "client_secret")
        idServer = try json.decodeOptional(String.self, at: "id_server")
        idAccessToken = try json.decodeOptional(String.self, at: "id_access_token")
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "sid", value: .string(sid)),
                JSONObject.Member(key: "client_secret", value: .string(clientSecret)),
                idServer.map { JSONObject.Member(key: "id_server", value: .string($0)) },
                idAccessToken.map { JSONObject.Member(key: "id_access_token", value: .string($0)) },
            ], extensions: JSONObject())
    }
}

/// What an OAuth token request asks for, with the secrets it carries.
package enum OAuthGrant: Sendable, Equatable {
    /// `authorization_code`: the code of the callback, the redirect URI of the attempt and its verifier.
    case authorizationCode(code: AuthorizationCode, redirectURI: String, verifier: PKCEVerifier)
    /// `refresh_token`.
    case refreshToken(RefreshToken)
    /// `urn:ietf:params:oauth:grant-type:device_code`.
    case deviceCode(DeviceCode)
}

/// A token request body (`oauthToken`): the public client ID and the grant.
package struct OAuthTokenRequest: Sendable, Equatable {
    /// The client ID of the dynamic registration.
    package let clientId: String
    /// The grant being exercised.
    package let grant: OAuthGrant

    /// A request exercising `grant` as `clientId`.
    package init(clientId: String, grant: OAuthGrant) {
        self.clientId = clientId
        self.grant = grant
    }

    /// The `application/x-www-form-urlencoded` body.
    package var form: FormBody {
        let fields: [QueryItem] =
            switch grant {
            case .authorizationCode(let code, let redirectURI, let verifier):
                [
                    QueryItem(name: "grant_type", value: "authorization_code"),
                    QueryItem(name: "code", value: code.revealForTokenRequest()),
                    QueryItem(name: "redirect_uri", value: redirectURI),
                    QueryItem(name: "client_id", value: clientId),
                    QueryItem(name: "code_verifier", value: verifier.revealForTokenRequest()),
                ]
            case .refreshToken(let token):
                [
                    QueryItem(name: "grant_type", value: "refresh_token"),
                    QueryItem(name: "refresh_token", value: token.revealForTokenRequest()),
                    QueryItem(name: "client_id", value: clientId),
                ]
            case .deviceCode(let deviceCode):
                [
                    QueryItem(name: "grant_type", value: "urn:ietf:params:oauth:grant-type:device_code"),
                    QueryItem(name: "device_code", value: deviceCode.revealForTokenRequest()),
                    QueryItem(name: "client_id", value: clientId),
                ]
            }
        return FormBody(fields: fields)
    }
}

/// A token revocation request body (`oauthRevoke`).
package struct OAuthRevocationRequest: Sendable, Equatable {
    /// The client ID of the dynamic registration.
    package let clientId: String
    /// The token to revoke.
    package let token: OAuthRevocableToken

    /// A revocation of `token`.
    package init(clientId: String, token: OAuthRevocableToken) {
        self.clientId = clientId
        self.token = token
    }

    /// The `application/x-www-form-urlencoded` body.
    package var form: FormBody {
        let (value, hint): (String, String) =
            switch token {
            case .access(let token): (token.revealForAuthorizationHeader(), "access_token")
            case .refresh(let token): (token.revealForTokenRequest(), "refresh_token")
            }
        return FormBody(fields: [
            QueryItem(name: "token", value: value),
            QueryItem(name: "token_type_hint", value: hint),
            QueryItem(name: "client_id", value: clientId),
        ])
    }
}

/// The token a revocation names.
package enum OAuthRevocableToken: Sendable, Equatable {
    /// An access token.
    case access(AccessToken)
    /// A refresh token.
    case refresh(RefreshToken)
}
