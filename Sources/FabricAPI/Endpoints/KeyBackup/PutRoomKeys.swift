import FabricCore
package import FabricJSON

/// Store several keys in the backup.
///
/// `PUT /_matrix/client/v3/room_keys/keys`
///
/// Added in Matrix v1.1.
package struct PutRoomKeys: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = KeyBackupRoomKeysUpdateResponse
    /// The operation.
    package static let operation = OperationID.putRoomKeys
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
    package static let pathTemplate = "/room_keys/keys"

    /// The backup in which to store the keys. Must be the current backup.
    package let version: BackupVersionID

    /// The JSON request body.
    package let request: PutRoomKeysRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        version: BackupVersionID,
        request: PutRoomKeysRequest
    ) {
        self.version = version
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("room_keys"), .literal("keys")])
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

/// The backed up keys for a room.
package struct PutRoomKeysRequestRoomsValue: JSONCodable, Equatable {
    /// A map of session IDs to key data.
    package let sessions: JSONMap<KeyBackupData>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        sessions: JSONMap<KeyBackupData>,
        extensions: JSONObject = JSONObject()
    ) {
        self.sessions = sessions
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        sessions = try json.decode(JSONMap<KeyBackupData>.self, at: "sessions")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "sessions", value: sessions.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["sessions"]
}

/// The JSON request body of putRoomKeys.
package struct PutRoomKeysRequest: JSONCodable, Equatable {
    /// A map of room IDs to room key backup data.
    package let rooms: JSONMap<PutRoomKeysRequestRoomsValue>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        rooms: JSONMap<PutRoomKeysRequestRoomsValue>,
        extensions: JSONObject = JSONObject()
    ) {
        self.rooms = rooms
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        rooms = try json.decode(JSONMap<PutRoomKeysRequestRoomsValue>.self, at: "rooms")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "rooms", value: rooms.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["rooms"]
}
