package import FabricCore

/// Retrieve a key from the backup.
///
/// `GET /_matrix/client/v3/room_keys/keys/{roomId}/{sessionId}`
///
/// Added in Matrix v1.1.
package struct GetRoomKeyBySessionId: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = KeyBackupData
    /// The operation.
    package static let operation = OperationID.getRoomKeyBySessionId
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_keys/keys/{roomId}/{sessionId}"

    /// The ID of the room that the requested key is for.
    package let roomId: RoomId

    /// The ID of the megolm session whose key is requested.
    package let sessionId: String

    /// The backup from which to retrieve the key.
    package let version: BackupVersionID

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        sessionId: String,
        version: BackupVersionID
    ) {
        self.roomId = roomId
        self.sessionId = sessionId
        self.version = version
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("room_keys"),
                .literal("keys"),
                .parameter(roomId.rawValue),
                .parameter(sessionId),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "version", value: version.rawValue)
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
