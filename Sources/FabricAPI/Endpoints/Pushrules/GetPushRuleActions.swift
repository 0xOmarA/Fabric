package import FabricJSON
package import FabricProtocol

/// The actions for a push rule
///
/// `GET /_matrix/client/v3/pushrules/global/{kind}/{ruleId}/actions`
package struct GetPushRuleActions: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetPushRuleActionsResponse
    /// The operation.
    package static let operation = OperationID.getPushRuleActions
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
    package static let pathTemplate = "/pushrules/global/{kind}/{ruleId}/actions"

    /// The kind of rule
    package let kind: GetPushRuleActionsKind

    /// The identifier for the rule.
    package let ruleId: String

    /// Creates the request; a missing required parameter does not compile.
    package init(
        kind: GetPushRuleActionsKind,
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
                .literal("actions"),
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

/// A JSON object defined by the specification (GetPushRuleActionsResponse).
package struct GetPushRuleActionsResponse: JSONCodable, Equatable {
    /// The action(s) to perform for this rule.
    package let actions: [JSONValue]

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        actions: [JSONValue],
        extensions: JSONObject = JSONObject()
    ) {
        self.actions = actions
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        actions = try json.decode([JSONValue].self, at: "actions")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "actions", value: actions.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["actions"]
}

/// The values of the GetPushRuleActionsKind field; other values are kept verbatim.
package enum GetPushRuleActionsKind: OpenStringEnum {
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
    package static var knownCases: [GetPushRuleActionsKind] { [.override, .underride, .sender, .room, .content] }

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
