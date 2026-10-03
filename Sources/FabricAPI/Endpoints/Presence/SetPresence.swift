package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Update this user's presence state.
///
/// `PUT /_matrix/client/v3/presence/{userId}/status`
package struct SetPresence: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.setPresence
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
    package static let pathTemplate = "/presence/{userId}/status"

    /// The user whose presence state to update.
    package let userId: UserId

    /// The JSON request body.
    package let request: SetPresenceRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        request: SetPresenceRequest
    ) {
        self.userId = userId
        self.request = request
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

/// A JSON object defined by the specification (SetPresenceRequest).
package struct SetPresenceRequest: JSONCodable, Equatable {
    /// The new presence state.
    package let presence: SetPresenceRequestPresence

    /// The status message to attach to this state.
    package let statusMsg: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        presence: SetPresenceRequestPresence,
        statusMsg: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.presence = presence
        self.statusMsg = statusMsg
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        presence = try json.decode(SetPresenceRequestPresence.self, at: "presence")
        statusMsg = try json.decodeOptional(String.self, at: "status_msg")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "presence", value: presence.jsonValue()),
                statusMsg.map { JSONObject.Member(key: "status_msg", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["presence", "status_msg"]
}

/// The new presence state.
package enum SetPresenceRequestPresence: OpenStringEnum {
    /// `online`.
    case online
    /// `offline`.
    case offline
    /// `unavailable`.
    case unavailable
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [SetPresenceRequestPresence] { [.online, .offline, .unavailable] }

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
