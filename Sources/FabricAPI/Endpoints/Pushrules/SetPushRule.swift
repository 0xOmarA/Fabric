package import FabricJSON
package import FabricProtocol

/// Add or change a push rule.
///
/// `PUT /_matrix/client/v3/pushrules/global/{kind}/{ruleId}`
package struct SetPushRule: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setPushRule
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/pushrules/global/{kind}/{ruleId}"

    /// The kind of rule
    package let kind: SetPushRuleKind

    /// The identifier for the rule. If the string starts with a dot ("."), the request MUST be rejected as
    /// this is reserved for server-default rules. Slashes ("/") and backslashes ("") are also not allowed.
    package let ruleId: String

    /// Use 'before' with a rule_id as its value to make the new rule the next-most important rule with
    /// respect to the given user defined rule. It is not possible to add a rule relative to a predefined
    /// server rule.
    package let before: String?

    /// This makes the new rule the next-less important rule relative to the given user defined rule. It is
    /// not possible to add a rule relative to a predefined server rule.
    package let after: String?

    /// The JSON request body.
    package let request: SetPushRuleRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        kind: SetPushRuleKind,
        ruleId: String,
        before: String? = nil,
        after: String? = nil,
        request: SetPushRuleRequest
    ) {
        self.kind = kind
        self.ruleId = ruleId
        self.before = before
        self.after = after
        self.request = request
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
        ([
            before.map { QueryItem(name: "before", value: $0) },
            after.map { QueryItem(name: "after", value: $0) }
        ] as [QueryItem?]).compactMap(\.self)
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(request.jsonValue()))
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

/// A JSON object defined by the specification (SetPushRuleRequest).
package struct SetPushRuleRequest: JSONCodable, Equatable {
    /// The action(s) to perform when the conditions for this rule are met.
    package let actions: [JSONValue]

    /// The conditions that must hold true for an event in order for a rule to be applied to an event. A rule
    /// with no conditions always matches. Only applicable to underride and override rules.
    package let conditions: [PushConditionEntry]?

    /// Only applicable to content rules. The glob-style pattern to match against.
    package let pattern: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        actions: [JSONValue],
        conditions: [PushConditionEntry]? = nil,
        pattern: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.actions = actions
        self.conditions = conditions
        self.pattern = pattern
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        actions = try json.decode([JSONValue].self, at: "actions")
        conditions = try json.decodeOptional([PushConditionEntry].self, at: "conditions")
        pattern = try json.decodeOptional(String.self, at: "pattern")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "actions", value: actions.jsonValue()),
                conditions.map { JSONObject.Member(key: "conditions", value: $0.jsonValue()) },
                pattern.map { JSONObject.Member(key: "pattern", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["actions", "conditions", "pattern"]
}

/// The values of the SetPushRuleKind field; other values are kept verbatim.
package enum SetPushRuleKind: OpenStringEnum {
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
    package static var knownCases: [SetPushRuleKind] { [.override, .underride, .sender, .room, .content] }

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
