package import FabricCore
package import FabricJSON

/// Strips all non-integrity-critical information out of an event.
///
/// `PUT /_matrix/client/v3/rooms/{roomId}/redact/{eventId}/{txnId}`
package struct RedactEvent: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = RedactEventResponse
    /// The operation.
    package static let operation = OperationID.redactEvent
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
    package static let pathTemplate = "/rooms/{roomId}/redact/{eventId}/{txnId}"

    /// The room from which to redact the event.
    package let roomId: RoomId

    /// The ID of the event to redact.
    package let eventId: EventId

    /// The transaction ID for this event. Clients should generate a unique ID; it will be used by the server
    /// to ensure idempotency of requests.
    package let txnId: TransactionId

    /// The JSON request body.
    package let request: RedactEventRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        eventId: EventId,
        txnId: TransactionId,
        request: RedactEventRequest = RedactEventRequest()
    ) {
        self.roomId = roomId
        self.eventId = eventId
        self.txnId = txnId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("redact"),
                .parameter(eventId.rawValue),
                .parameter(txnId.rawValue),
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

/// A JSON object defined by the specification (RedactEventRequest).
package struct RedactEventRequest: JSONCodable, Equatable {
    /// The reason for the event being redacted.
    package let reason: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        reason: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        reason = try json.decodeOptional(String.self, at: "reason")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                reason.map { JSONObject.Member(key: "reason", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["reason"]
}

/// A JSON object defined by the specification (RedactEventResponse).
package struct RedactEventResponse: JSONCodable, Equatable {
    /// A unique identifier for the event.
    package let eventId: EventId?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        eventId: EventId? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.eventId = eventId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        eventId = try json.decodeOptional(EventId.self, at: "event_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                eventId.map { JSONObject.Member(key: "event_id", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["event_id"]
}
