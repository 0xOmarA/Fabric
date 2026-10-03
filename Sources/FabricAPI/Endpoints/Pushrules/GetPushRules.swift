package import FabricJSON

/// Retrieve all push rulesets.
///
/// `GET /_matrix/client/v3/pushrules/`
package struct GetPushRules: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetPushRulesResponse
    /// The operation.
    package static let operation = OperationID.getPushRules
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
    package static let pathTemplate = "/pushrules/"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("pushrules"), .literal("")])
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

/// The global ruleset.
package struct GetPushRulesResponseGlobal: JSONCodable, Equatable {
    /// The content member.
    package let content: [PushRuleEntry]?

    /// The override member.
    package let override: [PushRuleEntry]?

    /// The room member.
    package let room: [PushRuleEntry]?

    /// The sender member.
    package let sender: [PushRuleEntry]?

    /// The underride member.
    package let underride: [PushRuleEntry]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        content: [PushRuleEntry]? = nil,
        override: [PushRuleEntry]? = nil,
        room: [PushRuleEntry]? = nil,
        sender: [PushRuleEntry]? = nil,
        underride: [PushRuleEntry]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.content = content
        self.override = override
        self.room = room
        self.sender = sender
        self.underride = underride
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        content = try json.decodeOptional([PushRuleEntry].self, at: "content")
        override = try json.decodeOptional([PushRuleEntry].self, at: "override")
        room = try json.decodeOptional([PushRuleEntry].self, at: "room")
        sender = try json.decodeOptional([PushRuleEntry].self, at: "sender")
        underride = try json.decodeOptional([PushRuleEntry].self, at: "underride")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                content.map { JSONObject.Member(key: "content", value: $0.jsonValue()) },
                override.map { JSONObject.Member(key: "override", value: $0.jsonValue()) },
                room.map { JSONObject.Member(key: "room", value: $0.jsonValue()) },
                sender.map { JSONObject.Member(key: "sender", value: $0.jsonValue()) },
                underride.map { JSONObject.Member(key: "underride", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["content", "override", "room", "sender", "underride"]
}

/// A JSON object defined by the specification (GetPushRulesResponse).
package struct GetPushRulesResponse: JSONCodable, Equatable {
    /// The global ruleset.
    package let global: GetPushRulesResponseGlobal

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        global: GetPushRulesResponseGlobal,
        extensions: JSONObject = JSONObject()
    ) {
        self.global = global
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        global = try json.decode(GetPushRulesResponseGlobal.self, at: "global")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "global", value: global.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["global"]
}
