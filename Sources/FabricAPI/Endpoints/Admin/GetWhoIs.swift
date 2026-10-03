package import FabricCore
package import FabricJSON

/// Gets information about a particular user.
///
/// `GET /_matrix/client/v3/admin/whois/{userId}`
package struct GetWhoIs: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetWhoIsResponse
    /// The operation.
    package static let operation = OperationID.getWhoIs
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
    package static let pathTemplate = "/admin/whois/{userId}"

    /// The user to look up.
    package let userId: UserId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId
    ) {
        self.userId = userId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("admin"),
                .literal("whois"),
                .parameter(userId.rawValue),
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

/// A JSON object defined by the specification (GetWhoIsResponseDevicesValueSessionsConnections).
package struct GetWhoIsResponseDevicesValueSessionsConnections: JSONCodable, Equatable {
    /// Most recently seen IP address of the session.
    package let ip: String?

    /// Unix timestamp that the session was last active.
    package let lastSeen: Int64?

    /// User agent string last seen in the session.
    package let userAgent: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        ip: String? = nil,
        lastSeen: Int64? = nil,
        userAgent: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.ip = ip
        self.lastSeen = lastSeen
        self.userAgent = userAgent
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        ip = try json.decodeOptional(String.self, at: "ip")
        lastSeen = try json.decodeOptional(Int64.self, at: "last_seen")
        userAgent = try json.decodeOptional(String.self, at: "user_agent")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                ip.map { JSONObject.Member(key: "ip", value: $0.jsonValue()) },
                lastSeen.map { JSONObject.Member(key: "last_seen", value: $0.jsonValue()) },
                userAgent.map { JSONObject.Member(key: "user_agent", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["ip", "last_seen", "user_agent"]
}

/// A JSON object defined by the specification (GetWhoIsResponseDevicesValueSessions).
package struct GetWhoIsResponseDevicesValueSessions: JSONCodable, Equatable {
    /// Information particular connections in the session.
    package let connections: [GetWhoIsResponseDevicesValueSessionsConnections]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        connections: [GetWhoIsResponseDevicesValueSessionsConnections]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.connections = connections
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        connections = try json.decodeOptional([GetWhoIsResponseDevicesValueSessionsConnections].self, at: "connections")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                connections.map { JSONObject.Member(key: "connections", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["connections"]
}

/// A JSON object defined by the specification (GetWhoIsResponseDevicesValue).
package struct GetWhoIsResponseDevicesValue: JSONCodable, Equatable {
    /// A user's sessions (i.e. what they did with an access token from one login).
    package let sessions: [GetWhoIsResponseDevicesValueSessions]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        sessions: [GetWhoIsResponseDevicesValueSessions]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.sessions = sessions
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        sessions = try json.decodeOptional([GetWhoIsResponseDevicesValueSessions].self, at: "sessions")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                sessions.map { JSONObject.Member(key: "sessions", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["sessions"]
}

/// A JSON object defined by the specification (GetWhoIsResponse).
package struct GetWhoIsResponse: JSONCodable, Equatable {
    /// The Matrix user ID of the user.
    package let userId: UserId?

    /// Each key is an identifier for one of the user's devices.
    package let devices: JSONMap<GetWhoIsResponseDevicesValue>?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        userId: UserId? = nil,
        devices: JSONMap<GetWhoIsResponseDevicesValue>? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.userId = userId
        self.devices = devices
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        userId = try json.decodeOptional(UserId.self, at: "user_id")
        devices = try json.decodeOptional(JSONMap<GetWhoIsResponseDevicesValue>.self, at: "devices")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                userId.map { JSONObject.Member(key: "user_id", value: $0.jsonValue()) },
                devices.map { JSONObject.Member(key: "devices", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["user_id", "devices"]
}
