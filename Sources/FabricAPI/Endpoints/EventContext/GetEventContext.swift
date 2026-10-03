package import FabricCore
package import FabricJSON

/// Get events and state around the specified event.
///
/// `GET /_matrix/client/v3/rooms/{roomId}/context/{eventId}`
package struct GetEventContext: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetEventContextResponse
    /// The operation.
    package static let operation = OperationID.getEventContext
    /// The HTTP method.
    package static let method = HTTPMethod.get
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.pagination
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/rooms/{roomId}/context/{eventId}"

    /// The room to get events from.
    package let roomId: RoomId

    /// The event to get context around.
    package let eventId: EventId

    /// The maximum number of context events to return. The limit applies to the sum of the events_before and
    /// events_after arrays. The requested event ID is always returned in event even if limit is 0. Defaults
    /// to 10.
    package let limit: Int64?

    /// A JSON RoomEventFilter to filter the returned events with. The filter is only applied to
    /// events_before, events_after, and state. It is not applied to the event itself. The filter may be
    /// applied before or/and after the limit parameter - whichever the homeserver prefers.
    package let filter: String?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        roomId: RoomId,
        eventId: EventId,
        limit: Int64? = nil,
        filter: String? = nil
    ) {
        self.roomId = roomId
        self.eventId = eventId
        self.limit = limit
        self.filter = filter
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("rooms"),
                .parameter(roomId.rawValue),
                .literal("context"),
                .parameter(eventId.rawValue),
            ])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            limit.map { QueryItem(name: "limit", value: String($0)) },
            filter.map { QueryItem(name: "filter", value: $0) }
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

/// The events and state surrounding the requested event.
package struct GetEventContextResponse: JSONCodable, Equatable {
    /// A token that can be used to paginate backwards with using GET /messages.
    package let start: String?

    /// A token that can be used to paginate forwards with using GET /messages.
    package let end: String?

    /// A list of room events that happened just before the requested event, in reverse-chronological order.
    package let eventsBefore: [ReceivedEvent]?

    /// Details of the requested event.
    package let event: ReceivedEvent?

    /// A list of room events that happened just after the requested event, in chronological order.
    package let eventsAfter: [ReceivedEvent]?

    /// The state of the room at the last event returned.
    package let state: [ReceivedEvent]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        start: String? = nil,
        end: String? = nil,
        eventsBefore: [ReceivedEvent]? = nil,
        event: ReceivedEvent? = nil,
        eventsAfter: [ReceivedEvent]? = nil,
        state: [ReceivedEvent]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.start = start
        self.end = end
        self.eventsBefore = eventsBefore
        self.event = event
        self.eventsAfter = eventsAfter
        self.state = state
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        start = try json.decodeOptional(String.self, at: "start")
        end = try json.decodeOptional(String.self, at: "end")
        eventsBefore = try json.decodeOptional([ReceivedEvent].self, at: "events_before")
        event = try json.decodeOptional(ReceivedEvent.self, at: "event")
        eventsAfter = try json.decodeOptional([ReceivedEvent].self, at: "events_after")
        state = try json.decodeOptional([ReceivedEvent].self, at: "state")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                start.map { JSONObject.Member(key: "start", value: $0.jsonValue()) },
                end.map { JSONObject.Member(key: "end", value: $0.jsonValue()) },
                eventsBefore.map { JSONObject.Member(key: "events_before", value: $0.jsonValue()) },
                event.map { JSONObject.Member(key: "event", value: $0.jsonValue()) },
                eventsAfter.map { JSONObject.Member(key: "events_after", value: $0.jsonValue()) },
                state.map { JSONObject.Member(key: "state", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["start", "end", "events_before", "event", "events_after", "state"]
}
