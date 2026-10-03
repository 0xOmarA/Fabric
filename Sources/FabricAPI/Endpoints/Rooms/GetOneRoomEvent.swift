package import FabricCore

/// Get a single event by event ID.
///
/// `GET /_matrix/client/v3/rooms/{roomId}/event/{eventId}`
package struct GetOneRoomEvent: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = ReceivedEvent
    /// The operation.
    package static let operation = OperationID.getOneRoomEvent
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
    package static let pathTemplate = "/rooms/{roomId}/event/{eventId}"

    /// The ID of the room the event is in.
    package let roomId: RoomId

    /// The event ID to get.
    package let eventId: EventId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        eventId: EventId
    ) {
        self.roomId = roomId
        self.eventId = eventId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("event"),
                .parameter(eventId.rawValue),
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
