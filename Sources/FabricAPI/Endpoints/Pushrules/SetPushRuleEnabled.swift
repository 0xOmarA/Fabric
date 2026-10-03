package import FabricJSON
package import FabricProtocol

/// Enable or disable a push rule.
///
/// `PUT /_matrix/client/v3/pushrules/global/{kind}/{ruleId}/enabled`
package struct SetPushRuleEnabled: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setPushRuleEnabled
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
    package static let pathTemplate = "/pushrules/global/{kind}/{ruleId}/enabled"

    /// The kind of rule
    package let kind: SetPushRuleEnabledKind

    /// The identifier for the rule.
    package let ruleId: String

    /// The JSON request body.
    package let request: SetPushRuleEnabledRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        kind: SetPushRuleEnabledKind,
        ruleId: String,
        request: SetPushRuleEnabledRequest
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
                .literal("enabled"),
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

/// A JSON object defined by the specification (SetPushRuleEnabledRequest).
package struct SetPushRuleEnabledRequest: JSONCodable, Equatable {
    /// Whether the push rule is enabled or not.
    package let enabled: Bool

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        enabled: Bool,
        extensions: JSONObject = JSONObject()
    ) {
        self.enabled = enabled
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        enabled = try json.decode(Bool.self, at: "enabled")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "enabled", value: enabled.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["enabled"]
}

/// The values of the SetPushRuleEnabledKind field; other values are kept verbatim.
package enum SetPushRuleEnabledKind: OpenStringEnum {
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
    package static var knownCases: [SetPushRuleEnabledKind] { [.override, .underride, .sender, .room, .content] }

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
