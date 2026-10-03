package import FabricCore
package import FabricJSON

/// Send an event to a given set of devices.
///
/// `PUT /_matrix/client/v3/sendToDevice/{eventType}/{txnId}`
package struct SendToDevice: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.sendToDevice
    /// The HTTP method.
    package static let method = HTTPMethod.put
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.idempotentWrite
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.keys
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/sendToDevice/{eventType}/{txnId}"

    /// The type of event to send.
    package let eventType: EventType

    /// The transaction ID for this event. Clients should generate an ID unique across requests with the same
    /// access token; it will be used by the server to ensure idempotency of requests.
    package let txnId: TransactionId

    /// The JSON request body.
    package let request: SendToDeviceRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        eventType: EventType,
        txnId: TransactionId,
        request: SendToDeviceRequest
    ) {
        self.eventType = eventType
        self.txnId = txnId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("sendToDevice"),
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

/// A JSON object defined by the specification (SendToDeviceRequest).
package struct SendToDeviceRequest: JSONCodable, Equatable {
    /// The messages to send. A map from user ID, to a map from device ID to message body. The device ID may
    /// also be *, meaning all known devices for the user.
    package let messages: JSONMap<JSONMap<JSONObject>>

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        messages: JSONMap<JSONMap<JSONObject>>,
        extensions: JSONObject = JSONObject()
    ) {
        self.messages = messages
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        messages = try json.decode(JSONMap<JSONMap<JSONObject>>.self, at: "messages")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "messages", value: messages.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["messages"]
}
