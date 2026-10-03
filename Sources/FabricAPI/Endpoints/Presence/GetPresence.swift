package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get this user's presence state.
///
/// `GET /_matrix/client/v3/presence/{userId}/status`
package struct GetPresence: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetPresenceResponse
    /// The operation.
    package static let operation = OperationID.getPresence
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
    package static let pathTemplate = "/presence/{userId}/status"

    /// The user whose presence state to get.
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
                .literal("presence"),
                .parameter(userId.rawValue),
                .literal("status"),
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

/// A JSON object defined by the specification (GetPresenceResponse).
package struct GetPresenceResponse: JSONCodable, Equatable {
    /// This user's presence.
    package let presence: GetPresenceResponsePresence

    /// The length of time in milliseconds since an action was performed by this user.
    package let lastActiveAgo: Int64?

    /// The state message for this user if one was set.
    package let statusMsg: String?

    /// Whether the user is currently active
    package let currentlyActive: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        presence: GetPresenceResponsePresence,
        lastActiveAgo: Int64? = nil,
        statusMsg: String? = nil,
        currentlyActive: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.presence = presence
        self.lastActiveAgo = lastActiveAgo
        self.statusMsg = statusMsg
        self.currentlyActive = currentlyActive
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        presence = try json.decode(GetPresenceResponsePresence.self, at: "presence")
        lastActiveAgo = try json.decodeOptional(Int64.self, at: "last_active_ago")
        statusMsg = try json.decodeOptional(String.self, at: "status_msg")
        currentlyActive = try json.decodeOptional(Bool.self, at: "currently_active")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "presence", value: presence.jsonValue()),
                lastActiveAgo.map { JSONObject.Member(key: "last_active_ago", value: $0.jsonValue()) },
                statusMsg.map { JSONObject.Member(key: "status_msg", value: $0.jsonValue()) },
                currentlyActive.map { JSONObject.Member(key: "currently_active", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["presence", "last_active_ago", "status_msg", "currently_active"]
}

/// This user's presence.
package enum GetPresenceResponsePresence: OpenStringEnum {
    /// `online`.
    case online
    /// `offline`.
    case offline
    /// `unavailable`.
    case unavailable
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetPresenceResponsePresence] { [.online, .offline, .unavailable] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .online: "online"
        case .offline: "offline"
        case .unavailable: "unavailable"
        case .unknown(let value): value
        }
    }
}
