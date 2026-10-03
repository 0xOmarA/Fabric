package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Gets the visibility of a room in the directory
///
/// `GET /_matrix/client/v3/directory/list/room/{roomId}`
package struct GetRoomVisibilityOnDirectory: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetRoomVisibilityOnDirectoryResponse
    /// The operation.
    package static let operation = OperationID.getRoomVisibilityOnDirectory
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.none
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/directory/list/room/{roomId}"

    /// The room ID.
    package let roomId: RoomId

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId
    ) {
        self.roomId = roomId
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("directory"),
                .literal("list"),
                .literal("room"),
                .parameter(roomId.rawValue),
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

/// A JSON object defined by the specification (GetRoomVisibilityOnDirectoryResponse).
package struct GetRoomVisibilityOnDirectoryResponse: JSONCodable, Equatable {
    /// The visibility of the room in the directory.
    package let visibility: GetRoomVisibilityOnDirectoryResponseVisibility?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        visibility: GetRoomVisibilityOnDirectoryResponseVisibility? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.visibility = visibility
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        visibility = try json.decodeOptional(GetRoomVisibilityOnDirectoryResponseVisibility.self, at: "visibility")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                visibility.map { JSONObject.Member(key: "visibility", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["visibility"]
}

/// The visibility of the room in the directory.
package enum GetRoomVisibilityOnDirectoryResponseVisibility: OpenStringEnum {
    /// `private`.
    case `private`
    /// `public`.
    case `public`
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetRoomVisibilityOnDirectoryResponseVisibility] { [.`private`, .`public`] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .`private`: "private"
        case .`public`: "public"
        case .unknown(let value): value
        }
    }
}
