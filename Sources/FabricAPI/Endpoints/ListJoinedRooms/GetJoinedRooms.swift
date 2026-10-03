package import FabricCore
package import FabricJSON

/// Lists the user's current rooms.
///
/// `GET /_matrix/client/v3/joined_rooms`
package struct GetJoinedRooms: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetJoinedRoomsResponse
    /// The operation.
    package static let operation = OperationID.getJoinedRooms
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.maintenance
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/joined_rooms"

    /// Creates the request; a missing required parameter does not compile.
    package init() {}

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("joined_rooms")])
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

/// A JSON object defined by the specification (GetJoinedRoomsResponse).
package struct GetJoinedRoomsResponse: JSONCodable, Equatable {
    /// The ID of each room in which the user has joined membership.
    package let joinedRooms: [RoomId]

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        joinedRooms: [RoomId],
        extensions: JSONObject = JSONObject()
    ) {
        self.joinedRooms = joinedRooms
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        joinedRooms = try json.decode([RoomId].self, at: "joined_rooms")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "joined_rooms", value: joinedRooms.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["joined_rooms"]
}
