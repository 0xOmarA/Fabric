import FabricCore
package import FabricJSON

/// Retrieve the keys from the backup.
///
/// `GET /_matrix/client/v3/room_keys/keys`
///
/// Added in Matrix v1.1.
package struct GetRoomKeys: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomKeysResponse
    /// The operation.
    package static let operation = OperationID.getRoomKeys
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
    package static let pathTemplate = "/room_keys/keys"

    /// The backup from which to retrieve the keys.
    package let version: BackupVersionID

    /// Creates the request; a missing required parameter does not compile.
    package init(
        version: BackupVersionID
    ) {
        self.version = version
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

/// The backed up keys for a room.
package struct GetRoomKeysResponseRoomsValue: JSONCodable, Equatable {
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

/// The 200 response of getRoomKeys.
package struct GetRoomKeysResponse: JSONCodable, Equatable {
    /// A map of room IDs to room key backup data.
    package let rooms: JSONMap<GetRoomKeysResponseRoomsValue>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        rooms: JSONMap<GetRoomKeysResponseRoomsValue>,
        extensions: JSONObject = JSONObject()
    ) {
        self.rooms = rooms
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        rooms = try json.decode(JSONMap<GetRoomKeysResponseRoomsValue>.self, at: "rooms")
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
