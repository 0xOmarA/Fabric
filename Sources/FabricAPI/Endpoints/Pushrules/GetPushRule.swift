package import FabricJSON
package import FabricProtocol

/// Retrieve a push rule.
///
/// `GET /_matrix/client/v3/pushrules/global/{kind}/{ruleId}`
package struct GetPushRule: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetPushRuleResponse
    /// The operation.
    package static let operation = OperationID.getPushRule
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/pushrules/global/{kind}/{ruleId}"

    /// The kind of rule
    package let kind: GetPushRuleKind

    /// The identifier for the rule.
    package let ruleId: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        kind: GetPushRuleKind,
        ruleId: String
    ) {
        self.kind = kind
        self.ruleId = ruleId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("pushrules"),
                .literal("global"),
                .parameter(kind.wireValue),
                .parameter(ruleId),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .none
    }

    /// The first-byte and idle deadlines of the request.
    package var timeout: TimeoutProfile {
        .standard
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}

/// The push rule.
package struct GetPushRuleResponse: JSONCodable, Equatable {
    /// The actions to perform when this rule is matched.
    package let actions: [PushAction]

    /// Whether this is a default rule, or has been set explicitly.
    package let `default`: Bool

    /// Whether the push rule is enabled or not.
    package let enabled: Bool

    /// The ID of this rule.
    package let ruleId: String

    /// The conditions that must hold true for an event in order for a rule to be applied to an event. A rule
    /// with no conditions always matches. Only applicable to underride and override rules.
    package let conditions: [PushConditionEntry]?

    /// The glob-style pattern to match against. Only applicable to content rules.
    package let pattern: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        actions: [PushAction],
        `default`: Bool,
        enabled: Bool,
        ruleId: String,
        conditions: [PushConditionEntry]? = nil,
        pattern: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.actions = actions
        self.`default` = `default`
        self.enabled = enabled
        self.ruleId = ruleId
        self.conditions = conditions
        self.pattern = pattern
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        actions = try json.decode([PushAction].self, at: "actions")
        `default` = try json.decode(Bool.self, at: "default")
        enabled = try json.decode(Bool.self, at: "enabled")
        ruleId = try json.decode(String.self, at: "rule_id")
        conditions = try json.decodeOptional([PushConditionEntry].self, at: "conditions")
        pattern = try json.decodeOptional(String.self, at: "pattern")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "actions", value: actions.jsonValue()),
                JSONObject.Member(key: "default", value: `default`.jsonValue()),
                JSONObject.Member(key: "enabled", value: enabled.jsonValue()),
                JSONObject.Member(key: "rule_id", value: ruleId.jsonValue()),
                conditions.map { JSONObject.Member(key: "conditions", value: $0.jsonValue()) },
                pattern.map { JSONObject.Member(key: "pattern", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["actions", "default", "enabled", "rule_id", "conditions", "pattern"]
}

/// The values of the GetPushRuleKind field; other values are kept verbatim.
package enum GetPushRuleKind: OpenStringEnum {
    /// `override`.
    case override
    /// `underride`.
    case underride
    /// `sender`.
    case sender
    /// `room`.
    case room
    /// `content`.
    case content
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetPushRuleKind] { [.override, .underride, .sender, .room, .content] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .override: "override"
        case .underride: "underride"
        case .sender: "sender"
        case .room: "room"
        case .content: "content"
        case .unknown(let value): value
        }
    }
}
