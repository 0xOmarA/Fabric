package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get the state identified by the type and key.
///
/// `GET /_matrix/client/v3/rooms/{roomId}/state/{eventType}/{stateKey}`
package struct GetRoomStateWithKey: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONValue
    /// The operation.
    package static let operation = OperationID.getRoomStateWithKey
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
    package static let pathTemplate = "/rooms/{roomId}/state/{eventType}/{stateKey}"

    /// The room to look up the state in.
    package let roomId: RoomId

    /// The type of state to look up.
    package let eventType: EventType

    /// The key of the state to look up. Defaults to an empty string. When an empty string, the trailing slash
    /// on this endpoint is optional.
    package let stateKey: StateKey

    /// The format to use for the returned data. content (the default) will return only the content of the
    /// state event. event will return the entire event in the usual format suitable for clients, including
    /// fields like event ID, sender and timestamp.
    package let format: GetRoomStateWithKeyFormat?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        eventType: EventType,
        stateKey: StateKey,
        format: GetRoomStateWithKeyFormat? = nil
    ) {
        self.roomId = roomId
        self.eventType = eventType
        self.stateKey = stateKey
        self.format = format
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("state"),
                .parameter(eventType.rawValue),
                .parameter(stateKey.rawValue),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            format.map { QueryItem(name: "format", value: $0.wireValue) }
        ] as [QueryItem?]).compactMap(\.self)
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

/// The values of the GetRoomStateWithKeyFormat field; other values are kept verbatim.
package enum GetRoomStateWithKeyFormat: OpenStringEnum {
    /// `content`.
    case content
    /// `event`.
    case event
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRoomStateWithKeyFormat] { [.content, .event] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .content: "content"
        case .event: "event"
        case .unknown(let value): value
        }
    }
}
