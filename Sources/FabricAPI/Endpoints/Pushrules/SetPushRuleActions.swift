package import FabricJSON
package import FabricProtocol

/// Set the actions for a push rule.
///
/// `PUT /_matrix/client/v3/pushrules/global/{kind}/{ruleId}/actions`
package struct SetPushRuleActions: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setPushRuleActions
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
    package static let pathTemplate = "/pushrules/global/{kind}/{ruleId}/actions"

    /// The kind of rule
    package let kind: SetPushRuleActionsKind

    /// The identifier for the rule.
    package let ruleId: String

    /// The JSON request body.
    package let request: SetPushRuleActionsRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        kind: SetPushRuleActionsKind,
        ruleId: String,
        request: SetPushRuleActionsRequest
    ) {
        self.kind = kind
        self.ruleId = ruleId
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
                .literal("actions"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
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

/// A JSON object defined by the specification (SetPushRuleActionsRequest).
package struct SetPushRuleActionsRequest: JSONCodable, Equatable {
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

/// The values of the SetPushRuleActionsKind field; other values are kept verbatim.
package enum SetPushRuleActionsKind: OpenStringEnum {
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
    package static var knownCases: [SetPushRuleActionsKind] { [.override, .underride, .sender, .room, .content] }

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
