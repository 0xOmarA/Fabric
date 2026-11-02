package import FabricCore
package import FabricJSON
package import FabricProtocol
package import Foundation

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

    /// The policies of `m.login.terms`, in the server's order, each with every translation the server sent. The spec
    /// says registration stops with an error when a parameter is invalid (`m.login.terms_params.yaml`), so nothing is
    /// left out: missing or malformed parameters, a policy without a `version` or a translation, or a translation
    /// without a `name` or a usable `url` throw the problem instead. An empty `policies` object is valid (the schema
    /// requires only the object) and reads as no policies: there is nothing to show or accept.
    package func termsPolicies() throws(TermsParametersProblem) -> [TermsPolicy] {
        guard case .object(let params)? = raw[JSONKey(AuthStageType.terms.wireValue)] else {
            throw .parametersMissing
        }
        guard case .object(let policies)? = params["policies"] else {
            throw .policiesMissing
        }
        var read: [TermsPolicy] = []
        for member in policies.members {
            do throws(TermsPolicyProblem) {
                read.append(try TermsPolicy(id: member.key.rawValue, value: member.value))
            } catch {
                throw .policy(id: member.key.rawValue, error)
            }
        }
        return read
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

/// One policy document of `m.login.terms`, with its translations. A policy always has at least one translation,
/// so the sheet always has a document to show and link.
package struct TermsPolicy: Sendable, Hashable {
    /// The policy identifier (the key in `policies`).
    package let id: String
    /// The version string the server wants accepted.
    package let version: String
    /// The translation the server listed first, held apart so a policy always has one.
    private let firstTranslation: TermsTranslation
    /// The translations after the first, in the server's order.
    private let laterTranslations: [TermsTranslation]

    /// A policy of the given parts; throws `noTranslation` when `translations` is empty, since a policy the user
    /// cannot read cannot be accepted.
    package init(id: String, version: String, translations: [TermsTranslation]) throws(TermsPolicyProblem) {
        guard let first = translations.first else {
            throw .noTranslation
        }
        self.id = id
        self.version = version
        firstTranslation = first
        laterTranslations = Array(translations.dropFirst())
    }

    /// Reads one policy object of `m.login.terms`: a `version` string and one translation object per language.
    init(id: String, value: JSONValue) throws(TermsPolicyProblem) {
        guard case .object(let object) = value else {
            throw .notAnObject
        }
        guard case .string(let version)? = object["version"] else {
            throw .versionMissing
        }
        var translations: [TermsTranslation] = []
        for member in object.members where member.key != "version" {
            do throws(TermsTranslationProblem) {
                translations.append(try TermsTranslation(language: member.key.rawValue, value: member.value))
            } catch {
                throw .translation(language: member.key.rawValue, error)
            }
        }
        try self.init(id: id, version: version, translations: translations)
    }

    /// The document by language, in the server's order; never empty.
    package var translations: [TermsTranslation] {
        [firstTranslation] + laterTranslations
    }

    /// The translation to show a user who reads `languages` (BCP 47 tags, most preferred first, as
    /// `Locale.preferredLanguages` lists them), as DESIGN 3.22.12 orders it. For each language in turn: the translation
    /// of exactly that tag, then one with the same language subtag (`en-GB` reads `en`, and failing that `en_US`);
    /// failing every language, an English one by the same rule; then the first code in sorted order. Tags compare
    /// without regard to case or to `_` against `-`, and of several translations with the same subtag the bare
    /// subtag comes first, then the first in sorted order, so the choice never depends on the order of the server's
    /// JSON members.
    package func translation(preferring languages: [String]) -> TermsTranslation {
        for language in languages + ["en"] {
            if let match = Self.match(Self.normalized(language), in: translations) {
                return match
            }
        }
        return laterTranslations.reduce(firstTranslation) { first, next in Self.sortsBefore(next, first) ? next : first }
    }

    /// The translation for the normalized `tag` among `available`: the same tag, then the bare language subtag, then
    /// the first in sorted order with that subtag; `nil` when none has the subtag.
    private static func match(_ tag: String, in available: [TermsTranslation]) -> TermsTranslation? {
        if let exact = available.first(where: { normalized($0.language) == tag }) {
            return exact
        }
        let base = baseLanguage(of: tag)
        if let bare = available.first(where: { normalized($0.language) == base }) {
            return bare
        }
        let sameLanguage = available.filter { baseLanguage(of: normalized($0.language)) == base }
        return sameLanguage.reduce(TermsTranslation?.none) { first, next in
            guard let first else {
                return next
            }
            return sortsBefore(next, first) ? next : first
        }
    }

    /// Whether `left`'s code sorts before `right`'s: by the normalized code, then by the code as sent.
    private static func sortsBefore(_ left: TermsTranslation, _ right: TermsTranslation) -> Bool {
        let leftCode = normalized(left.language)
        let rightCode = normalized(right.language)
        return leftCode == rightCode ? left.language < right.language : leftCode < rightCode
    }

    /// A language tag in lowercase with `-` separators, so `en_GB`, `en-gb` and `en-GB` compare equal.
    private static func normalized(_ tag: String) -> String {
        tag.lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// The primary language subtag of a normalized tag (`zh` of `zh-hant-tw`).
    private static func baseLanguage(of tag: String) -> String {
        String(tag.prefix { $0 != "-" })
    }
}

/// One language of a policy document. Its address is an absolute `https` or `http` URL with a host, the only kind
/// the specification allows, so the sheet never links a script, a file or another scheme.
package struct TermsTranslation: Sendable, Hashable {
    /// The language tag (`en`, `fr`).
    package let language: String
    /// The policy's name in that language.
    package let name: String
    /// Where the document is.
    package let url: URL

    /// A translation of the given parts; throws `urlUnusable` unless `url` is an absolute `https` or `http` URL with
    /// a host.
    package init(language: String, name: String, url: String) throws(TermsTranslationProblem) {
        guard let address = URL(string: url), let scheme = address.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = address.host(), !host.isEmpty
        else {
            throw .urlUnusable
        }
        self.language = language
        self.name = name
        self.url = address
    }

    /// Reads one translation object: a `name` string and a `url` string.
    init(language: String, value: JSONValue) throws(TermsTranslationProblem) {
        guard case .object(let entry) = value else {
            throw .notAnObject
        }
        guard case .string(let name)? = entry["name"] else {
            throw .nameMissing
        }
        guard case .string(let url)? = entry["url"] else {
            throw .urlMissing
        }
        try self.init(language: language, name: name, url: url)
    }
}

/// Why the parameters of an `m.login.terms` stage cannot be shown (`m.login.terms_params.yaml`). The spec says
/// registration stops with an error presented to the user, so the planner ends the exchange with this problem
/// instead of asking the user to accept documents Fabric could not show.
package enum TermsParametersProblem: Error, Sendable, Hashable {
    /// `params` has no `m.login.terms` object.
    case parametersMissing
    /// The stage's parameters have no `policies` object.
    case policiesMissing
    /// The policy of this identifier is unusable.
    case policy(id: String, TermsPolicyProblem)
}

/// Why one policy of `m.login.terms` is unusable.
package enum TermsPolicyProblem: Error, Sendable, Hashable {
    /// The policy is not a JSON object.
    case notAnObject
    /// The policy has no `version` string.
    case versionMissing
    /// The policy has no translation.
    case noTranslation
    /// The translation of this language tag is unusable.
    case translation(language: String, TermsTranslationProblem)
}

/// Why one translation of a terms policy is unusable.
package enum TermsTranslationProblem: Error, Sendable, Hashable {
    /// The translation is not a JSON object.
    case notAnObject
    /// The translation has no `name` string.
    case nameMissing
    /// The translation has no `url` string.
    case urlMissing
    /// The `url` is not an absolute `https` or `http` URL with a host.
    case urlUnusable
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
