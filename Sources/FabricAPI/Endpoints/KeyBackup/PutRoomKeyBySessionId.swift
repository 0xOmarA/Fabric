package import FabricCore

/// Store a key in the backup.
///
/// `PUT /_matrix/client/v3/room_keys/keys/{roomId}/{sessionId}`
///
/// Added in Matrix v1.1.
package struct PutRoomKeyBySessionId: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = KeyBackupRoomKeysUpdateResponse
    /// The operation.
    package static let operation = OperationID.putRoomKeyBySessionId
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_keys/keys/{roomId}/{sessionId}"

    /// The ID of the room that the key is for.
    package let roomId: RoomId

    /// The ID of the megolm session that the key is for.
    package let sessionId: String

    /// The backup in which to store the key. Must be the current backup.
    package let version: BackupVersionID

    /// The JSON request body.
    package let request: KeyBackupData

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        sessionId: String,
        version: BackupVersionID,
        request: KeyBackupData
    ) {
        self.roomId = roomId
        self.sessionId = sessionId
        self.version = version
        self.request = request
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
