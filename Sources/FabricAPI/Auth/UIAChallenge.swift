package import FabricCore
package import FabricJSON
package import FabricProtocol

/// A UIA stage type; the set is open (backbone 8.2).
package enum AuthStageType: OpenStringEnum {
    /// `m.login.password`.
    case password
    /// `m.login.recaptcha`.
    case recaptcha
    /// `m.login.sso`.
    case sso
    /// `m.login.email.identity`.
    case emailIdentity
    /// `m.login.msisdn`.
    case msisdn
    /// `m.login.dummy`.
    case dummy
    /// `m.login.registration_token`.
    case registrationToken
    /// `m.login.terms`.
    case terms
    /// `m.oauth` (an account-management URL; tuwunel uses it for the cross-signing reset).
    case oauth
    /// Any other stage, kept verbatim and completed through the fallback page.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [AuthStageType] {
        [.password, .recaptcha, .sso, .emailIdentity, .msisdn, .dummy, .registrationToken, .terms, .oauth]
    }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .password: "m.login.password"
        case .recaptcha: "m.login.recaptcha"
        case .sso: "m.login.sso"
        case .emailIdentity: "m.login.email.identity"
        case .msisdn: "m.login.msisdn"
        case .dummy: "m.login.dummy"
        case .registrationToken: "m.login.registration_token"
        case .terms: "m.login.terms"
        case .oauth: "m.oauth"
        case .unknown(let value): value
        }
    }
}

/// The server's identifier of one UIA exchange. Opaque.
package struct UIASessionID: ByteIdentified, JSONCodable {
    /// The session text.
    package let rawValue: String

    /// Validates a session ID: non-empty, without NUL.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard !rawValue.isEmpty else {
            throw .empty
        }
        guard !rawValue.utf8.contains(0) else {
            throw .containsNul
        }
        self.rawValue = rawValue
    }

    /// Decodes a session ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            self = try UIASessionID(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "identifier.uiaSession.\(error)")))
        }
    }
}

/// One acceptable sequence of stages.
package struct UIAFlow: JSONCodable, Sendable, Hashable {
    /// The stages in the order the server lists them.
    package let stages: [AuthStageType]
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A flow of `stages`.
    package init(stages: [AuthStageType], extensions: JSONObject = JSONObject()) {
        self.stages = stages
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        stages = try json.decode([AuthStageType].self, at: "stages")
        extensions = try json.unmodelledMembers(except: ["stages"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled([JSONObject.Member(key: "stages", value: stages.jsonValue())], extensions: extensions)
    }
}

/// Per-stage parameters of a challenge, kept as the server sent them with typed readers for the ones Fabric
/// understands.
package struct UIAParams: JSONCodable, Sendable, Hashable {
    /// The `params` object: stage type to that stage's parameters.
    package let raw: JSONObject

    /// Parameters as received.
    package init(raw: JSONObject = JSONObject()) {
        self.raw = raw
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        raw = try JSONObject(json: json)
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        .object(raw)
    }

    /// The policies of `m.login.terms`, in the server's order; malformed policies are left out.
    package var termsPolicies: [TermsPolicy] {
        guard case .object(let params)? = raw[JSONKey(AuthStageType.terms.wireValue)],
            case .object(let policies)? = params["policies"]
        else {
            return []
        }
        return policies.members.compactMap { TermsPolicy(id: $0.key.rawValue, value: $0.value) }
    }

    /// The reCAPTCHA site key of `m.login.recaptcha`.
    package var recaptchaPublicKey: String? {
        guard case .object(let params)? = raw[JSONKey(AuthStageType.recaptcha.wireValue)],
            case .string(let key)? = params["public_key"]
        else {
            return nil
        }
        return key
    }

    /// The account-management URL of `m.oauth`.
    package var accountManagementURL: String? {
        guard case .object(let params)? = raw[JSONKey(AuthStageType.oauth.wireValue)], case .string(let url)? = params["url"]
        else {
            return nil
        }
        return url
    }
}

/// One policy document of `m.login.terms`, with its translations.
package struct TermsPolicy: Sendable, Hashable {
    /// The policy identifier (the key in `policies`).
    package let id: String
    /// The version string the server wants accepted.
    package let version: String
    /// The document by language, in the server's order.
    package let translations: [TermsTranslation]

    /// A policy of the given parts.
    package init(id: String, version: String, translations: [TermsTranslation]) {
        self.id = id
        self.version = version
        self.translations = translations
    }

    /// Reads one policy object; `nil` when it has no version or no translation.
    init?(id: String, value: JSONValue) {
        guard case .object(let object) = value, case .string(let version)? = object["version"] else {
            return nil
        }
        let translations = object.members.compactMap { member -> TermsTranslation? in
            guard member.key != "version", case .object(let entry) = member.value, case .string(let name)? = entry["name"],
                case .string(let url)? = entry["url"]
            else {
                return nil
            }
            return TermsTranslation(language: member.key.rawValue, name: name, url: url)
        }
        guard !translations.isEmpty else {
            return nil
        }
        self.id = id
        self.version = version
        self.translations = translations
    }
}

/// One language of a policy document.
package struct TermsTranslation: Sendable, Hashable {
    /// The language tag (`en`, `fr`).
    package let language: String
    /// The policy's name in that language.
    package let name: String
    /// Where the document is.
    package let url: String

    /// A translation of the given parts.
    package init(language: String, name: String, url: String) {
        self.language = language
        self.name = name
        self.url = url
    }
}

/// Whether the last stage attempt failed.
package enum StageError: Sendable, Hashable {
    /// No error in this response.
    case none
    /// The stage was attempted and rejected (wrong password, invalid token).
    case rejected(MatrixErrorKind)
}

/// A 401 UIA response (`NetworkFailure.interactiveAuthRequired`).
package struct UIAChallenge: JSONCodable, Sendable, Hashable {
    /// Server session; absent only when the server omitted the key.
    package let session: UIASessionID?
    /// Acceptable flows in server order.
    package let flows: [UIAFlow]
    /// Stages already completed in this session.
    package let completed: [AuthStageType]
    /// Per-stage parameters (terms policies, `m.oauth` URL, recaptcha public key).
    package let params: UIAParams
    /// The error of the last stage attempt, if the 401 carried one.
    package let stageError: StageError
    /// Members the specification does not define here (the error members among them), kept verbatim.
    package let extensions: JSONObject

    /// A challenge.
    package init(
        session: UIASessionID?, flows: [UIAFlow], completed: [AuthStageType] = [], params: UIAParams = UIAParams(),
        stageError: StageError = .none, extensions: JSONObject = JSONObject()
    ) {
        self.session = session
        self.flows = flows
        self.completed = completed
        self.params = params
        self.stageError = stageError
        self.extensions = extensions
    }

    /// Decodes the body of a 401 that carries `flows`.
    package init(json: JSONView) throws(JSONDecodingError) {
        session = try json.decodeOptional(UIASessionID.self, at: "session")
        flows = try json.decode([UIAFlow].self, at: "flows")
        completed = try json.decodeOptional([AuthStageType].self, at: "completed") ?? []
        params = try json.decodeOptional(UIAParams.self, at: "params") ?? UIAParams()
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
        if json["errcode"] == nil {
            stageError = .none
        } else {
            stageError = .rejected(try MatrixErrorBody(json: json).kind)
        }
    }

    /// Encodes the body; `completed` and `params` are written only when they carry something, as servers
    /// omit them in a first challenge.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "flows", value: flows.jsonValue()),
                params.raw.members.isEmpty ? nil : JSONObject.Member(key: "params", value: params.jsonValue()),
                session.map { JSONObject.Member(key: "session", value: $0.jsonValue()) },
                completed.isEmpty ? nil : JSONObject.Member(key: "completed", value: completed.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; the error members stay in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["session", "flows", "completed", "params"]
}
