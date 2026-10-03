package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Get the closest event ID to the given timestamp
///
/// `GET /_matrix/client/v1/rooms/{roomId}/timestamp_to_event`
///
/// Added in Matrix v1.6.
package struct GetEventByTimestamp: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetEventByTimestampResponse
    /// The operation.
    package static let operation = OperationID.getEventByTimestamp
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.fetch
    /// The prefix family of the path.
    package static let base = APIBase.clientV1
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/timestamp_to_event"

    /// The ID of the room to search
    package let roomId: RoomId

    /// The timestamp to search from, as given in milliseconds since the Unix epoch.
    package let ts: Int64

    /// The direction in which to search. f for forwards, b for backwards.
    package let dir: GetEventByTimestampDir

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        ts: Int64,
        dir: GetEventByTimestampDir
    ) {
        self.roomId = roomId
        self.ts = ts
        self.dir = dir
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("timestamp_to_event"),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            QueryItem(name: "ts", value: String(ts)),
            QueryItem(name: "dir", value: dir.wireValue)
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

/// A JSON object defined by the specification (GetEventByTimestampResponse).
package struct GetEventByTimestampResponse: JSONCodable, Equatable {
    /// The ID of the event found
    package let eventId: EventId

    /// The event's timestamp, in milliseconds since the Unix epoch. This makes it easy to do a quick
    /// comparison to see if the event_id fetched is too far out of range to be useful for your use case.
    package let originServerTs: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        eventId: EventId,
        originServerTs: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.eventId = eventId
        self.originServerTs = originServerTs
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        eventId = try json.decode(EventId.self, at: "event_id")
        originServerTs = try json.decode(Int64.self, at: "origin_server_ts")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "event_id", value: eventId.jsonValue()),
                JSONObject.Member(key: "origin_server_ts", value: originServerTs.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["event_id", "origin_server_ts"]
}

/// The values of the GetEventByTimestampDir field; other values are kept verbatim.
package enum GetEventByTimestampDir: OpenStringEnum {
    /// `f`.
    case f
    /// `b`.
    case b
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [GetEventByTimestampDir] { [.f, .b] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .f: "f"
        case .b: "b"
        case .unknown(let value): value
        }
    }
}
