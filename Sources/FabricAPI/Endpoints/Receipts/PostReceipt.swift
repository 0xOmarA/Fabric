package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Send a receipt for the given event ID.
///
/// `POST /_matrix/client/v3/rooms/{roomId}/receipt/{receiptType}/{eventId}`
package struct PostReceipt: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = JSONObject
    /// The operation.
    package static let operation = OperationID.postReceipt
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
    package static let pathTemplate = "/rooms/{roomId}/receipt/{receiptType}/{eventId}"

    /// The room in which to send the event.
    package let roomId: RoomId

    /// The type of receipt to send. This can also be m.fully_read as an alternative to /read_markers.
    package let receiptType: PostReceiptReceiptType

    /// The event ID to acknowledge up to.
    package let eventId: EventId

    /// The JSON request body.
    package let request: PostReceiptRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        receiptType: PostReceiptReceiptType,
        eventId: EventId,
        request: PostReceiptRequest = PostReceiptRequest()
    ) {
        self.roomId = roomId
        self.receiptType = receiptType
        self.eventId = eventId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("receipt"),
                .parameter(receiptType.wireValue),
                .parameter(eventId.rawValue),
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

/// A JSON object defined by the specification (PostReceiptRequest).
package struct PostReceiptRequest: JSONCodable, Equatable {
    /// The thread root's event ID (or main) for which thread this receipt is intended to be under. If not
    /// specified, the read receipt is *unthreaded* (default).
    package let threadId: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        threadId: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.threadId = threadId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        threadId = try json.decodeOptional(String.self, at: "thread_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                threadId.map { JSONObject.Member(key: "thread_id", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["thread_id"]
}

/// The values of the PostReceiptReceiptType field; other values are kept verbatim.
package enum PostReceiptReceiptType: OpenStringEnum {
    /// `m.read`.
    case mRead
    /// `m.read.private`.
    case mReadPrivate
    /// `m.fully_read`.
    case mFullyRead
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [PostReceiptReceiptType] { [.mRead, .mReadPrivate, .mFullyRead] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .mRead: "m.read"
        case .mReadPrivate: "m.read.private"
        case .mFullyRead: "m.fully_read"
        case .unknown(let value): value
        }
    }
}
