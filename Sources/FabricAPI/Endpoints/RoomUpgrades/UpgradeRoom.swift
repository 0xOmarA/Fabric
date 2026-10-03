package import FabricCore
package import FabricJSON

/// Upgrades a room to a new room version.
///
/// `POST /_matrix/client/v3/rooms/{roomId}/upgrade`
package struct UpgradeRoom: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = UpgradeRoomResponse
    /// The operation.
    package static let operation = OperationID.upgradeRoom
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.nonIdempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/upgrade"

    /// The ID of the room to upgrade.
    package let roomId: RoomId

    /// The JSON request body.
    package let request: UpgradeRoomRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        request: UpgradeRoomRequest
    ) {
        self.roomId = roomId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("upgrade"),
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

/// A JSON object defined by the specification (UpgradeRoomRequest).
package struct UpgradeRoomRequest: JSONCodable, Equatable {
    /// The new version for the room.
    package let newVersion: String

    /// When upgrading to a room version which supports additional creators, the user IDs which should be
    /// considered room creators in addition to the user performing the upgrade.
    package let additionalCreators: [String]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        newVersion: String,
        additionalCreators: [String]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.newVersion = newVersion
        self.additionalCreators = additionalCreators
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        newVersion = try json.decode(String.self, at: "new_version")
        additionalCreators = try json.decodeOptional([String].self, at: "additional_creators")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "new_version", value: newVersion.jsonValue()),
                additionalCreators.map { JSONObject.Member(key: "additional_creators", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["new_version", "additional_creators"]
}

/// A JSON object defined by the specification (UpgradeRoomResponse).
package struct UpgradeRoomResponse: JSONCodable, Equatable {
    /// The ID of the new room.
    package let replacementRoom: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        replacementRoom: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.replacementRoom = replacementRoom
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        replacementRoom = try json.decode(String.self, at: "replacement_room")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "replacement_room", value: replacementRoom.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["replacement_room"]
}
