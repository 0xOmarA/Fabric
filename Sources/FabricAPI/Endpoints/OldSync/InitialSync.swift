package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get the user's current state.
///
/// `GET /_matrix/client/v3/initialSync`
///
/// Deprecated by the specification.
package struct InitialSync: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = InitialSyncResponse
    /// The operation.
    package static let operation = OperationID.initialSync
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
    package static let pathTemplate = "/initialSync"

    /// The maximum number of messages to return for each room.
    package let limit: Int64?

    /// Whether to include rooms that the user has left. If false then only rooms that the user has been
    /// invited to or has joined are included. If set to true then rooms that the user has left are included
    /// as well. By default this is false.
    package let archived: Bool?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        limit: Int64? = nil,
        archived: Bool? = nil
    ) {
        self.limit = limit
        self.archived = archived
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("initialSync")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            limit.map { QueryItem(name: "limit", value: String($0)) },
            archived.map { QueryItem(name: "archived", value: $0 ? "true" : "false") }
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

/// The pagination chunk for this room.
package struct InitialSyncResponseRoomsMessages: JSONCodable, Equatable {
    /// A token which correlates to the start of chunk. Can be passed to /rooms/<room_id>/messages to retrieve
    /// earlier events.
    package let start: String?

    /// A token which correlates to the end of chunk. Can be passed to /rooms/<room_id>/messages to retrieve
    /// later events.
    package let end: String

    /// If the user is a member of the room this will be a list of the most recent messages for this room. If
    /// the user has left the room this will be the messages that preceded them leaving. This array will
    /// consist of at most limit elements.
    package let chunk: [ReceivedEvent]

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        start: String? = nil,
        end: String,
        chunk: [ReceivedEvent],
        extensions: JSONObject = JSONObject()
    ) {
        self.start = start
        self.end = end
        self.chunk = chunk
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        start = try json.decodeOptional(String.self, at: "start")
        end = try json.decode(String.self, at: "end")
        chunk = try json.decode([ReceivedEvent].self, at: "chunk")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                start.map { JSONObject.Member(key: "start", value: $0.jsonValue()) },
                JSONObject.Member(key: "end", value: end.jsonValue()),
                JSONObject.Member(key: "chunk", value: chunk.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["start", "end", "chunk"]
}

/// A JSON object defined by the specification (InitialSyncResponseRooms).
package struct InitialSyncResponseRooms: JSONCodable, Equatable {
    /// The ID of this room.
    package let roomId: RoomId

    /// The user's membership state in this room.
    package let membership: InitialSyncResponseRoomsMembership

    /// The invite event if membership is invite
    package let invite: ReceivedEvent?

    /// The pagination chunk for this room.
    package let messages: InitialSyncResponseRoomsMessages?

    /// If the user is a member of the room this will be the current state of the room as a list of events. If
    /// the user has left the room this will be the state of the room when they left it.
    package let state: [ReceivedEvent]?

    /// Whether this room is visible to the /publicRooms API or not.
    package let visibility: InitialSyncResponseRoomsVisibility?

    /// The private data that this user has attached to this room.
    package let accountData: [JSONValue]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        roomId: RoomId,
        membership: InitialSyncResponseRoomsMembership,
        invite: ReceivedEvent? = nil,
        messages: InitialSyncResponseRoomsMessages? = nil,
        state: [ReceivedEvent]? = nil,
        visibility: InitialSyncResponseRoomsVisibility? = nil,
        accountData: [JSONValue]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.roomId = roomId
        self.membership = membership
        self.invite = invite
        self.messages = messages
        self.state = state
        self.visibility = visibility
        self.accountData = accountData
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        roomId = try json.decode(RoomId.self, at: "room_id")
        membership = try json.decode(InitialSyncResponseRoomsMembership.self, at: "membership")
        invite = try json.decodeOptional(ReceivedEvent.self, at: "invite")
        messages = try json.decodeOptional(InitialSyncResponseRoomsMessages.self, at: "messages")
        state = try json.decodeOptional([ReceivedEvent].self, at: "state")
        visibility = try json.decodeOptional(InitialSyncResponseRoomsVisibility.self, at: "visibility")
        accountData = try json.decodeOptional([JSONValue].self, at: "account_data")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "room_id", value: roomId.jsonValue()),
                JSONObject.Member(key: "membership", value: membership.jsonValue()),
                invite.map { JSONObject.Member(key: "invite", value: $0.jsonValue()) },
                messages.map { JSONObject.Member(key: "messages", value: $0.jsonValue()) },
                state.map { JSONObject.Member(key: "state", value: $0.jsonValue()) },
                visibility.map { JSONObject.Member(key: "visibility", value: $0.jsonValue()) },
                accountData.map { JSONObject.Member(key: "account_data", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["room_id", "membership", "invite", "messages", "state", "visibility", "account_data"]
}

/// A JSON object defined by the specification (InitialSyncResponse).
package struct InitialSyncResponse: JSONCodable, Equatable {
    /// A token which correlates to the end of the timelines returned. This token should be used with the
    /// /events endpoint to listen for new events.
    package let end: String

    /// A list of presence events.
    package let presence: [JSONValue]

    /// The rooms member.
    package let rooms: [InitialSyncResponseRooms]

    /// The global private data created by this user.
    package let accountData: [JSONValue]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        end: String,
        presence: [JSONValue],
        rooms: [InitialSyncResponseRooms],
        accountData: [JSONValue]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.end = end
        self.presence = presence
        self.rooms = rooms
        self.accountData = accountData
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        end = try json.decode(String.self, at: "end")
        presence = try json.decode([JSONValue].self, at: "presence")
        rooms = try json.decode([InitialSyncResponseRooms].self, at: "rooms")
        accountData = try json.decodeOptional([JSONValue].self, at: "account_data")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "end", value: end.jsonValue()),
                JSONObject.Member(key: "presence", value: presence.jsonValue()),
                JSONObject.Member(key: "rooms", value: rooms.jsonValue()),
                accountData.map { JSONObject.Member(key: "account_data", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["end", "presence", "rooms", "account_data"]
}

/// The user's membership state in this room.
package enum InitialSyncResponseRoomsMembership: OpenStringEnum {
    /// `invite`.
    case invite
    /// `join`.
    case join
    /// `leave`.
    case leave
    /// `ban`.
    case ban
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [InitialSyncResponseRoomsMembership] { [.invite, .join, .leave, .ban] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .invite: "invite"
        case .join: "join"
        case .leave: "leave"
        case .ban: "ban"
        case .unknown(let value): value
        }
    }
}

/// Whether this room is visible to the /publicRooms API or not.
package enum InitialSyncResponseRoomsVisibility: OpenStringEnum {
    /// `private`.
    case `private`
    /// `public`.
    case `public`
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [InitialSyncResponseRoomsVisibility] { [.`private`, .`public`] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .`private`: "private"
        case .`public`: "public"
        case .unknown(let value): value
        }
    }
}
