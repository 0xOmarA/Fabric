package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get the m.room.member events for the room.
///
/// `GET /_matrix/client/v3/rooms/{roomId}/members`
package struct GetMembersByRoom: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetMembersByRoomResponse
    /// The operation.
    package static let operation = OperationID.getMembersByRoom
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
    package static let pathTemplate = "/rooms/{roomId}/members"

    /// The room to get the member events for.
    package let roomId: RoomId

    /// The point in time (pagination token) to return members for in the room. This token can be obtained
    /// from a prev_batch token returned for each room by the sync API. Defaults to the current state of the
    /// room, as determined by the server.
    package let at: String?

    /// The kind of membership to filter for. Defaults to no filtering if unspecified. When specified
    /// alongside not_membership, the two parameters create an 'or' condition: either the membership *is* the
    /// same as membership **or** *is not* the same as not_membership.
    package let membership: GetMembersByRoomMembership?

    /// The kind of membership to exclude from the results. Defaults to no filtering if unspecified.
    package let notMembership: GetMembersByRoomNotMembership?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        at: String? = nil,
        membership: GetMembersByRoomMembership? = nil,
        notMembership: GetMembersByRoomNotMembership? = nil
    ) {
        self.roomId = roomId
        self.at = at
        self.membership = membership
        self.notMembership = notMembership
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("members"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            at.map { QueryItem(name: "at", value: $0) },
            membership.map { QueryItem(name: "membership", value: $0.wireValue) },
            notMembership.map { QueryItem(name: "not_membership", value: $0.wireValue) }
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

/// A JSON object defined by the specification (GetMembersByRoomResponse).
package struct GetMembersByRoomResponse: JSONCodable, Equatable {
    /// The chunk member.
    package let chunk: [ReceivedEvent]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        chunk: [ReceivedEvent]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.chunk = chunk
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        chunk = try json.decodeOptional([ReceivedEvent].self, at: "chunk")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                chunk.map { JSONObject.Member(key: "chunk", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["chunk"]
}

/// The values of the GetMembersByRoomMembership field; other values are kept verbatim.
package enum GetMembersByRoomMembership: OpenStringEnum {
    /// `join`.
    case join
    /// `invite`.
    case invite
    /// `knock`.
    case knock
    /// `leave`.
    case leave
    /// `ban`.
    case ban
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetMembersByRoomMembership] { [.join, .invite, .knock, .leave, .ban] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .join: "join"
        case .invite: "invite"
        case .knock: "knock"
        case .leave: "leave"
        case .ban: "ban"
        case .unknown(let value): value
        }
    }
}

/// The values of the GetMembersByRoomNotMembership field; other values are kept verbatim.
package enum GetMembersByRoomNotMembership: OpenStringEnum {
    /// `join`.
    case join
    /// `invite`.
    case invite
    /// `knock`.
    case knock
    /// `leave`.
    case leave
    /// `ban`.
    case ban
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetMembersByRoomNotMembership] { [.join, .invite, .knock, .leave, .ban] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .join: "join"
        case .invite: "invite"
        case .knock: "knock"
        case .leave: "leave"
        case .ban: "ban"
        case .unknown(let value): value
        }
    }
}
