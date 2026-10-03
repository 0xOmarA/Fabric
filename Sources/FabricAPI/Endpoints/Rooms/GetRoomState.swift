package import FabricCore

/// Get all state events in the current state of a room.
///
/// `GET /_matrix/client/v3/rooms/{roomId}/state`
package struct GetRoomState: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = [ReceivedEvent]
    /// The operation.
    package static let operation = OperationID.getRoomState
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
    package static let pathTemplate = "/rooms/{roomId}/state"

    /// The room to look up the state for.
    package let roomId: RoomId

    /// How long the request may wait for bytes; chosen by the caller.
    package let profile: TimeoutProfile

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        profile: TimeoutProfile = .computed(attempt: 0)
    ) {
        self.roomId = roomId
        self.profile = profile
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("state"),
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
        profile
    }

    /// Decodes the success response.
    package static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response {
        try ResponseDecoding.decode(Response.self, from: response)
    }
}
