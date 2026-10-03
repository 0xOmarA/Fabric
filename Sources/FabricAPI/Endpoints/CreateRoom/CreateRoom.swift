package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Create a new room
///
/// `POST /_matrix/client/v3/createRoom`
package struct CreateRoom: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = CreateRoomResponse
    /// The operation.
    package static let operation = OperationID.createRoom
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
    package static let pathTemplate = "/createRoom"

    /// The JSON request body.
    package let request: CreateRoomRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        request: CreateRoomRequest = CreateRoomRequest()
    ) {
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("createRoom")])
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

/// A JSON object defined by the specification (CreateRoomRequestInitialState).
package struct CreateRoomRequestInitialState: JSONCodable, Equatable {
    /// The type of event to send.
    package let type: String

    /// The state_key of the state event. Defaults to an empty string.
    package let stateKey: String?

    /// The content of the event.
    package let content: JSONObject

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        type: String,
        stateKey: String? = nil,
        content: JSONObject,
        extensions: JSONObject = JSONObject()
    ) {
        self.type = type
        self.stateKey = stateKey
        self.content = content
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decode(String.self, at: "type")
        stateKey = try json.decodeOptional(String.self, at: "state_key")
        content = try json.decode(JSONObject.self, at: "content")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "type", value: type.jsonValue()),
                stateKey.map { JSONObject.Member(key: "state_key", value: $0.jsonValue()) },
                JSONObject.Member(key: "content", value: content.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["type", "state_key", "content"]
}

/// A JSON object defined by the specification (CreateRoomRequest).
package struct CreateRoomRequest: JSONCodable, Equatable {
    /// The room's visibility in the server's published room directory. Defaults to private.
    package let visibility: CreateRoomRequestVisibility?

    /// The desired room alias **local part**. If this is included, a room alias will be created and mapped to
    /// the newly created room. The alias will belong on the *same* homeserver which created the room. For
    /// example, if this was set to "foo" and sent to the homeserver "example.com" the complete room alias
    /// would be #foo:example.com.
    package let roomAliasName: String?

    /// If this is included, an m.room.name event will be sent into the room to indicate the name for the
    /// room. This overwrites any m.room.name event in initial_state.
    package let name: String?

    /// If this is included, an m.room.topic event with a text/plain mimetype will be sent into the room to
    /// indicate the topic for the room. This overwrites any m.room.topic event in initial_state.
    package let topic: String?

    /// A list of user IDs to invite to the room. This will tell the server to invite everyone in the list to
    /// the newly created room.
    package let invite: [UserId]?

    /// A list of objects representing third-party IDs to invite into the room.
    package let invite3pid: [Invite3pid]?

    /// The room version to set for the room. If not provided, the homeserver is to use its configured
    /// default. If provided, the homeserver will return a 400 error with the errcode
    /// M_UNSUPPORTED_ROOM_VERSION if it does not support the room version.
    package let roomVersion: String?

    /// Extra keys, such as m.federate, to be added to the content of the m.room.create event.
    package let creationContent: JSONObject?

    /// A list of state events to set in the new room. This allows the user to override the default state
    /// events set in the new room. The expected format of the state events are an object with type, state_key
    /// and content keys set.
    package let initialState: [CreateRoomRequestInitialState]?

    /// Convenience parameter for setting various default state events based on a preset.
    package let preset: CreateRoomRequestPreset?

    /// This flag makes the server set the is_direct flag on the m.room.member events sent to the users in
    /// invite and invite_3pid. See Direct Messaging for more information.
    package let isDirect: Bool?

    /// The power level content to override in the default power level event. This object is applied on top of
    /// the generated m.room.power_levels event content prior to it being sent to the room. Defaults to
    /// overriding nothing.
    package let powerLevelContentOverride: JSONObject?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        visibility: CreateRoomRequestVisibility? = nil,
        roomAliasName: String? = nil,
        name: String? = nil,
        topic: String? = nil,
        invite: [UserId]? = nil,
        invite3pid: [Invite3pid]? = nil,
        roomVersion: String? = nil,
        creationContent: JSONObject? = nil,
        initialState: [CreateRoomRequestInitialState]? = nil,
        preset: CreateRoomRequestPreset? = nil,
        isDirect: Bool? = nil,
        powerLevelContentOverride: JSONObject? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.visibility = visibility
        self.roomAliasName = roomAliasName
        self.name = name
        self.topic = topic
        self.invite = invite
        self.invite3pid = invite3pid
        self.roomVersion = roomVersion
        self.creationContent = creationContent
        self.initialState = initialState
        self.preset = preset
        self.isDirect = isDirect
        self.powerLevelContentOverride = powerLevelContentOverride
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        visibility = try json.decodeOptional(CreateRoomRequestVisibility.self, at: "visibility")
        roomAliasName = try json.decodeOptional(String.self, at: "room_alias_name")
        name = try json.decodeOptional(String.self, at: "name")
        topic = try json.decodeOptional(String.self, at: "topic")
        invite = try json.decodeOptional([UserId].self, at: "invite")
        invite3pid = try json.decodeOptional([Invite3pid].self, at: "invite_3pid")
        roomVersion = try json.decodeOptional(String.self, at: "room_version")
        creationContent = try json.decodeOptional(JSONObject.self, at: "creation_content")
        initialState = try json.decodeOptional([CreateRoomRequestInitialState].self, at: "initial_state")
        preset = try json.decodeOptional(CreateRoomRequestPreset.self, at: "preset")
        isDirect = try json.decodeOptional(Bool.self, at: "is_direct")
        powerLevelContentOverride = try json.decodeOptional(JSONObject.self, at: "power_level_content_override")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                visibility.map { JSONObject.Member(key: "visibility", value: $0.jsonValue()) },
                roomAliasName.map { JSONObject.Member(key: "room_alias_name", value: $0.jsonValue()) },
                name.map { JSONObject.Member(key: "name", value: $0.jsonValue()) },
                topic.map { JSONObject.Member(key: "topic", value: $0.jsonValue()) },
                invite.map { JSONObject.Member(key: "invite", value: $0.jsonValue()) },
                invite3pid.map { JSONObject.Member(key: "invite_3pid", value: $0.jsonValue()) },
                roomVersion.map { JSONObject.Member(key: "room_version", value: $0.jsonValue()) },
                creationContent.map { JSONObject.Member(key: "creation_content", value: $0.jsonValue()) },
                initialState.map { JSONObject.Member(key: "initial_state", value: $0.jsonValue()) },
                preset.map { JSONObject.Member(key: "preset", value: $0.jsonValue()) },
                isDirect.map { JSONObject.Member(key: "is_direct", value: $0.jsonValue()) },
                powerLevelContentOverride.map { JSONObject.Member(key: "power_level_content_override", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["visibility", "room_alias_name", "name", "topic", "invite", "invite_3pid", "room_version", "creation_content", "initial_state", "preset", "is_direct", "power_level_content_override"]
}

/// Information about the newly created room.
package struct CreateRoomResponse: JSONCodable, Equatable {
    /// The created room's ID.
    package let roomId: RoomId

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        roomId: RoomId,
        extensions: JSONObject = JSONObject()
    ) {
        self.roomId = roomId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        roomId = try json.decode(RoomId.self, at: "room_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "room_id", value: roomId.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["room_id"]
}

/// The room's visibility in the server's published room directory. Defaults to private.
package enum CreateRoomRequestVisibility: OpenStringEnum {
    /// `public`.
    case `public`
    /// `private`.
    case `private`
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [CreateRoomRequestVisibility] { [.`public`, .`private`] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .`public`: "public"
        case .`private`: "private"
        case .unknown(let value): value
        }
    }
}

/// Convenience parameter for setting various default state events based on a preset.
package enum CreateRoomRequestPreset: OpenStringEnum {
    /// `private_chat`.
    case privateChat
    /// `public_chat`.
    case publicChat
    /// `trusted_private_chat`.
    case trustedPrivateChat
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [CreateRoomRequestPreset] { [.privateChat, .publicChat, .trustedPrivateChat] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .privateChat: "private_chat"
        case .publicChat: "public_chat"
        case .trustedPrivateChat: "trusted_private_chat"
        case .unknown(let value): value
        }
    }
}
