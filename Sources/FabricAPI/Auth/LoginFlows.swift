package import FabricCore
package import FabricJSON
package import FabricProtocol

/// The legacy sign-in methods of a homeserver (`getLoginFlows`).
package struct LoginFlows: JSONCodable, Sendable, Hashable {
    /// The flows in server order.
    package let flows: [LoginFlow]
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// Flows as a server would send them.
    package init(flows: [LoginFlow], extensions: JSONObject = JSONObject()) {
        self.flows = flows
        self.extensions = extensions
    }

    /// Decodes the body of `GET /login`.
    package init(json: JSONView) throws(JSONDecodingError) {
        flows = try json.decode([LoginFlow].self, at: "flows")
        extensions = try json.unmodelledMembers(except: ["flows"])
    }

    /// Encodes the body.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled([JSONObject.Member(key: "flows", value: flows.jsonValue())], extensions: extensions)
    }

    /// The first flow of `type`, if the server offers it.
    package func flow(of type: LoginFlowType) -> LoginFlow? {
        flows.first { $0.type == type }
    }
}

/// One legacy sign-in method.
package struct LoginFlow: JSONCodable, Sendable, Hashable {
    /// The login type, supplied as the `type` when logging in.
    package let type: LoginFlowType
    /// For `m.login.token`: whether the homeserver supports `POST /login/get_token`.
    package let getLoginToken: Bool?
    /// For `m.login.sso`: the identity providers to offer.
    package let identityProviders: [IdentityProvider]?
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A flow.
    package init(
        type: LoginFlowType, getLoginToken: Bool? = nil, identityProviders: [IdentityProvider]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.type = type
        self.getLoginToken = getLoginToken
        self.identityProviders = identityProviders
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decode(LoginFlowType.self, at: "type")
        getLoginToken = try json.decodeOptional(Bool.self, at: "get_login_token")
        identityProviders = try json.decodeOptional([IdentityProvider].self, at: "identity_providers")
        extensions = try json.unmodelledMembers(except: ["type", "get_login_token", "identity_providers"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "type", value: type.jsonValue()),
                getLoginToken.map { JSONObject.Member(key: "get_login_token", value: .bool($0)) },
                identityProviders.map { JSONObject.Member(key: "identity_providers", value: $0.jsonValue()) },
            ], extensions: extensions)
    }
}

/// A login type; the set is open.
package enum LoginFlowType: OpenStringEnum {
    /// `m.login.password`.
    case password
    /// `m.login.token`.
    case token
    /// `m.login.sso`.
    case sso
    /// `m.login.application_service`.
    case applicationService
    /// A login type this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [LoginFlowType] { [.password, .token, .sso, .applicationService] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .password: "m.login.password"
        case .token: "m.login.token"
        case .sso: "m.login.sso"
        case .applicationService: "m.login.application_service"
        case .unknown(let value): value
        }
    }
}

/// An identity provider offered by an `m.login.sso` flow.
package struct IdentityProvider: JSONCodable, Sendable, Hashable {
    /// The opaque identifier chosen by the homeserver.
    package let id: String
    /// The human-readable name, shown to the user.
    package let name: UserText
    /// An optional `mxc://` icon.
    package let icon: MxcUri?
    /// An optional UI hint for a common provider.
    package let brand: String?
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A provider.
    package init(id: String, name: UserText, icon: MxcUri? = nil, brand: String? = nil, extensions: JSONObject = JSONObject()) {
        self.id = id
        self.name = name
        self.icon = icon
        self.brand = brand
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        id = try json.decode(String.self, at: "id")
        name = try json.decode(UserText.self, at: "name")
        icon = try json.decodeOptional(MxcUri.self, at: "icon")
        brand = try json.decodeOptional(String.self, at: "brand")
        extensions = try json.unmodelledMembers(except: ["id", "name", "icon", "brand"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "id", value: .string(id)),
                JSONObject.Member(key: "name", value: name.jsonValue()),
                icon.map { JSONObject.Member(key: "icon", value: $0.jsonValue()) },
                brand.map { JSONObject.Member(key: "brand", value: .string($0)) },
            ], extensions: extensions)
    }
}
