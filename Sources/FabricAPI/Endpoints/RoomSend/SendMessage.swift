package import FabricCore
package import FabricJSON

/// Send a message event to the given room.
///
/// `PUT /_matrix/client/v3/rooms/{roomId}/send/{eventType}/{txnId}`
package struct SendMessage: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = SendMessageResponse
    /// The operation.
    package static let operation = OperationID.sendMessage
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.send
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/send/{eventType}/{txnId}"

    /// The room to send the event to.
    package let roomId: RoomId

    /// The type of event to send.
    package let eventType: EventType

    /// The transaction ID for this event. Clients should generate an ID unique across requests with the same
    /// access token; it will be used by the server to ensure idempotency of requests.
    package let txnId: TransactionId

    /// The JSON request body, kept as the caller built it.
    package let content: JSONObject

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        eventType: EventType,
        txnId: TransactionId,
        content: JSONObject
    ) {
        self.roomId = roomId
        self.eventType = eventType
        self.txnId = txnId
        self.content = content
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("send"),
                .parameter(eventType.rawValue),
                .parameter(txnId.rawValue),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        []
    }

    /// The request body.
    package var body: RequestBody {
        .json(EncodedJSON(content.jsonValue()))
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

/// A JSON object defined by the specification (SendMessageResponse).
package struct SendMessageResponse: JSONCodable, Equatable {
    /// A unique identifier for the event.
    package let eventId: EventId

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        eventId: EventId,
        extensions: JSONObject = JSONObject()
    ) {
        self.eventId = eventId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        eventId = try json.decode(EventId.self, at: "event_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "event_id", value: eventId.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["event_id"]
}
