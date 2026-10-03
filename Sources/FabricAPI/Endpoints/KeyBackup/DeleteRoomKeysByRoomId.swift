package import FabricCore

/// Delete the keys from the backup for a given room.
///
/// `DELETE /_matrix/client/v3/room_keys/keys/{roomId}`
///
/// Added in Matrix v1.1.
package struct DeleteRoomKeysByRoomId: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = KeyBackupRoomKeysUpdateResponse
    /// The operation.
    package static let operation = OperationID.deleteRoomKeysByRoomId
    /// The HTTP method.
    package static let method = HTTPMethod.delete
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/room_keys/keys/{roomId}"

    /// The ID of the room that the specified key is for.
    package let roomId: RoomId

    /// The backup from which to delete the key.
    package let version: BackupVersionID

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        version: BackupVersionID
    ) {
        self.roomId = roomId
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
