package import FabricCore
package import FabricJSON
package import FabricProtocol
package import Foundation

/// The OAuth 2.0 authorisation server metadata of a homeserver (`getAuthMetadata`, RFC 8414 as the Matrix
/// specification profiles it). Persisted with the session so refresh needs no network lookup offline (C58).
///
/// The specification lists the endpoints as required; servers that leave one out still decode, and the
/// optional endpoint is absent, because a missing registration or device endpoint must not hide the
/// sign-in methods that do work.
package struct AuthServerMetadata: JSONCodable, Sendable, Hashable {
    /// The issuer identifier.
    package let issuer: String
    /// The authorisation endpoint of the authorisation code grant.
    package let authorizationEndpoint: EndpointURL
    /// The token endpoint of every grant.
    package let tokenEndpoint: EndpointURL
    /// The revocation endpoint that logs a client out.
    package let revocationEndpoint: EndpointURL?
    /// The dynamic client registration endpoint.
    package let registrationEndpoint: EndpointURL?
    /// The device authorisation endpoint (RFC 8628, Matrix v1.18).
    package let deviceAuthorizationEndpoint: EndpointURL?
    /// The response types the authorisation endpoint accepts.
    package let responseTypesSupported: [String]
    /// The grant types the token endpoint accepts.
    package let grantTypesSupported: [String]
    /// The response modes the authorisation endpoint accepts.
    package let responseModesSupported: [String]
    /// The PKCE code challenge methods the authorisation endpoint accepts.
    package let codeChallengeMethodsSupported: [String]
    /// The OpenID Connect prompt values the authorisation endpoint accepts (`create`).
    package let promptValuesSupported: [String]?
    /// Where the user manages their account.
    package let accountManagementURI: String?
    /// The actions the account-management URL supports.
    package let accountManagementActionsSupported: [AccountManagementAction]?
    /// Members the specification does not define here, kept verbatim.
    package let extensions: JSONObject

    /// Metadata of the given members.
    package init(
        issuer: String, authorizationEndpoint: EndpointURL, tokenEndpoint: EndpointURL,
        revocationEndpoint: EndpointURL? = nil, registrationEndpoint: EndpointURL? = nil,
        deviceAuthorizationEndpoint: EndpointURL? = nil, responseTypesSupported: [String] = ["code"],
        grantTypesSupported: [String] = ["authorization_code", "refresh_token"],
        responseModesSupported: [String] = ["query", "fragment"],
        codeChallengeMethodsSupported: [String] = ["S256"], promptValuesSupported: [String]? = nil,
        accountManagementURI: String? = nil, accountManagementActionsSupported: [AccountManagementAction]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.revocationEndpoint = revocationEndpoint
        self.registrationEndpoint = registrationEndpoint
        self.deviceAuthorizationEndpoint = deviceAuthorizationEndpoint
        self.responseTypesSupported = responseTypesSupported
        self.grantTypesSupported = grantTypesSupported
        self.responseModesSupported = responseModesSupported
        self.codeChallengeMethodsSupported = codeChallengeMethodsSupported
        self.promptValuesSupported = promptValuesSupported
        self.accountManagementURI = accountManagementURI
        self.accountManagementActionsSupported = accountManagementActionsSupported
        self.extensions = extensions
    }

    /// Decodes the body of `GET /auth_metadata`.
    package init(json: JSONView) throws(JSONDecodingError) {
        issuer = try json.decode(String.self, at: "issuer")
        authorizationEndpoint = try json.decode(EndpointURL.self, at: "authorization_endpoint")
        tokenEndpoint = try json.decode(EndpointURL.self, at: "token_endpoint")
        revocationEndpoint = try json.decodeOptional(EndpointURL.self, at: "revocation_endpoint")
        registrationEndpoint = try json.decodeOptional(EndpointURL.self, at: "registration_endpoint")
        deviceAuthorizationEndpoint = try json.decodeOptional(EndpointURL.self, at: "device_authorization_endpoint")
        responseTypesSupported = try json.decodeOptional([String].self, at: "response_types_supported") ?? []
        grantTypesSupported = try json.decodeOptional([String].self, at: "grant_types_supported") ?? []
        responseModesSupported = try json.decodeOptional([String].self, at: "response_modes_supported") ?? []
        codeChallengeMethodsSupported = try json.decodeOptional([String].self, at: "code_challenge_methods_supported") ?? []
        promptValuesSupported = try json.decodeOptional([String].self, at: "prompt_values_supported")
        accountManagementURI = try json.decodeOptional(String.self, at: "account_management_uri")
        accountManagementActionsSupported = try json.decodeOptional(
            [AccountManagementAction].self, at: "account_management_actions_supported")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the metadata in the order of the specification's example.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "issuer", value: .string(issuer)),
                JSONObject.Member(key: "authorization_endpoint", value: authorizationEndpoint.jsonValue()),
                JSONObject.Member(key: "token_endpoint", value: tokenEndpoint.jsonValue()),
                registrationEndpoint.map { JSONObject.Member(key: "registration_endpoint", value: $0.jsonValue()) },
                deviceAuthorizationEndpoint.map {
                    JSONObject.Member(key: "device_authorization_endpoint", value: $0.jsonValue())
                },
                revocationEndpoint.map { JSONObject.Member(key: "revocation_endpoint", value: $0.jsonValue()) },
                JSONObject.Member(key: "response_types_supported", value: responseTypesSupported.jsonValue()),
                JSONObject.Member(key: "grant_types_supported", value: grantTypesSupported.jsonValue()),
                JSONObject.Member(key: "response_modes_supported", value: responseModesSupported.jsonValue()),
                JSONObject.Member(key: "code_challenge_methods_supported", value: codeChallengeMethodsSupported.jsonValue()),
                promptValuesSupported.map { JSONObject.Member(key: "prompt_values_supported", value: $0.jsonValue()) },
                accountManagementURI.map { JSONObject.Member(key: "account_management_uri", value: .string($0)) },
                accountManagementActionsSupported.map {
                    JSONObject.Member(key: "account_management_actions_supported", value: $0.jsonValue())
                },
            ], extensions: extensions)
    }

    /// Whether the token endpoint accepts the device authorisation grant, which needs the device endpoint
    /// too.
    package var supportsDeviceGrant: Bool {
        deviceAuthorizationEndpoint != nil && grantTypesSupported.contains(OAuthGrantTypeName.deviceCode)
    }

    /// Whether the server accepts `prompt=create`, the sign-up request of the authorisation code grant.
    package var supportsRegistrationPrompt: Bool {
        promptValuesSupported?.contains("create") ?? false
    }

    /// The account-management URL for `action`, when the server states one and supports the action; a
    /// device action carries the device ID.
    package func accountManagementURL(for action: AccountManagementAction, deviceId: DeviceId? = nil) -> URL? {
        guard let base = accountManagementURI, var components = URLComponents(string: base),
            accountManagementActionsSupported?.contains(action) ?? false
        else {
            return nil
        }
        let items = [URLQueryItem(name: "action", value: action.wireValue)] + (deviceId.map { [URLQueryItem(name: "device_id", value: $0.rawValue)] } ?? [])
        components.queryItems = (components.queryItems ?? []) + items
        return components.url
    }

    /// The keys this model reads.
    private static let modelledKeys: Set<JSONKey> = [
        "issuer", "authorization_endpoint", "token_endpoint", "revocation_endpoint", "registration_endpoint",
        "device_authorization_endpoint", "response_types_supported", "grant_types_supported",
        "response_modes_supported", "code_challenge_methods_supported", "prompt_values_supported",
        "account_management_uri", "account_management_actions_supported",
    ]
}

/// The grant type names of the token endpoint.
package enum OAuthGrantTypeName {
    /// `authorization_code`.
    package static let authorizationCode = "authorization_code"
    /// `refresh_token`.
    package static let refreshToken = "refresh_token"
    /// `urn:ietf:params:oauth:grant-type:device_code`.
    package static let deviceCode = "urn:ietf:params:oauth:grant-type:device_code"
}

/// An action the account-management URL supports (`action` query parameter, v1.18).
package enum AccountManagementAction: OpenStringEnum {
    /// `org.matrix.profile`: view or edit the profile.
    case profile
    /// `org.matrix.devices_list`: list sessions.
    case devicesList
    /// `org.matrix.device_view`: view one session.
    case deviceView
    /// `org.matrix.device_delete`: sign a session out.
    case deviceDelete
    /// `org.matrix.account_deactivate`: deactivate the account.
    case accountDeactivate
    /// `org.matrix.cross_signing_reset`: approve a cross-signing reset.
    case crossSigningReset
    /// An action this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [AccountManagementAction] {
        [.profile, .devicesList, .deviceView, .deviceDelete, .accountDeactivate, .crossSigningReset]
    }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .profile: "org.matrix.profile"
        case .devicesList: "org.matrix.devices_list"
        case .deviceView: "org.matrix.device_view"
        case .deviceDelete: "org.matrix.device_delete"
        case .accountDeactivate: "org.matrix.account_deactivate"
        case .crossSigningReset: "org.matrix.cross_signing_reset"
        case .unknown(let value): value
        }
    }
}

/// An endpoint address decodes from and encodes to its URL text.
extension EndpointURL: JSONCodable {
    /// Decodes a URL text, failing with a constraint violation for text that is not an absolute http(s) URL.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            try self.init(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "endpointUrl.\(error)")))
        }
    }

    /// Encodes the URL text.
    package func jsonValue() -> JSONValue {
        .string(text)
    }
}
