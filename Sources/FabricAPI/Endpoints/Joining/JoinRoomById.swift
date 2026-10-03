package import FabricCore
package import FabricJSON

/// Join the requesting user to a particular room.
///
/// `POST /_matrix/client/v3/rooms/{roomId}/join`
package struct JoinRoomById: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JoinRoomByIdResponse
    /// The operation.
    package static let operation = OperationID.joinRoomById
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/join"

    /// The room identifier (not alias) to join.
    package let roomId: RoomId

    /// The JSON request body.
    package let request: JoinRoomByIdRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        request: JoinRoomByIdRequest = JoinRoomByIdRequest()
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
                .literal("join"),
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

/// If supplied, the homeserver must verify that it matches a pending m.room.third_party_invite event in the
/// room, and perform key validity checking if required by the event.
package struct JoinRoomByIdRequestThirdPartySigned: JSONCodable, Equatable {
    /// The Matrix ID of the user who issued the invite.
    package let sender: UserId

    /// The Matrix ID of the invitee.
    package let mxid: UserId

    /// The state key of the m.third_party_invite event.
    package let token: String

    /// A signatures object containing a signature of the entire signed object.
    package let signatures: JSONMap<JSONMap<String>>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        sender: UserId,
        mxid: UserId,
        token: String,
        signatures: JSONMap<JSONMap<String>>,
        extensions: JSONObject = JSONObject()
    ) {
        self.sender = sender
        self.mxid = mxid
        self.token = token
        self.signatures = signatures
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        sender = try json.decode(UserId.self, at: "sender")
        mxid = try json.decode(UserId.self, at: "mxid")
        token = try json.decode(String.self, at: "token")
        signatures = try json.decode(JSONMap<JSONMap<String>>.self, at: "signatures")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "sender", value: sender.jsonValue()),
                JSONObject.Member(key: "mxid", value: mxid.jsonValue()),
                JSONObject.Member(key: "token", value: token.jsonValue()),
                JSONObject.Member(key: "signatures", value: signatures.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["sender", "mxid", "token", "signatures"]
}

/// A JSON object defined by the specification (JoinRoomByIdRequest).
package struct JoinRoomByIdRequest: JSONCodable, Equatable {
    /// If supplied, the homeserver must verify that it matches a pending m.room.third_party_invite event in
    /// the room, and perform key validity checking if required by the event.
    package let thirdPartySigned: JoinRoomByIdRequestThirdPartySigned?

    /// Optional reason to be included as the reason on the subsequent membership event.
    package let reason: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        thirdPartySigned: JoinRoomByIdRequestThirdPartySigned? = nil,
        reason: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.thirdPartySigned = thirdPartySigned
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        thirdPartySigned = try json.decodeOptional(JoinRoomByIdRequestThirdPartySigned.self, at: "third_party_signed")
        reason = try json.decodeOptional(String.self, at: "reason")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                thirdPartySigned.map { JSONObject.Member(key: "third_party_signed", value: $0.jsonValue()) },
                reason.map { JSONObject.Member(key: "reason", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["third_party_signed", "reason"]
}

/// A JSON object defined by the specification (JoinRoomByIdResponse).
package struct JoinRoomByIdResponse: JSONCodable, Equatable {
    /// The joined room ID.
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
