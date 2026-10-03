package import FabricCore
package import FabricJSON

/// Gets a list of events that the user has been notified about
///
/// `GET /_matrix/client/v3/notifications`
package struct GetNotifications: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = GetNotificationsResponse
    /// The operation.
    package static let operation = OperationID.getNotifications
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
    package static let pathTemplate = "/notifications"

    /// Pagination token to continue from. This should be the next_token returned from an earlier call to this
    /// endpoint.
    package let from: String?

    /// Limit on the number of events to return in this request.
    package let limit: Int64?

    /// Allows basic filtering of events returned. Supply highlight to return only events where the
    /// notification had the highlight tweak set.
    package let only: String?

    /// Creates the request; a missing required parameter does not compile.
    package init(
        from: String? = nil,
        limit: Int64? = nil,
        only: String? = nil
    ) {
        self.from = from
        self.limit = limit
        self.only = only
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("notifications")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            from.map { QueryItem(name: "from", value: $0) },
            limit.map { QueryItem(name: "limit", value: String($0)) },
            only.map { QueryItem(name: "only", value: $0) }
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

/// A JSON object defined by the specification (GetNotificationsResponseNotifications).
package struct GetNotificationsResponseNotifications: JSONCodable, Equatable {
    /// The action(s) to perform when the conditions for this rule are met. See Push Rules: API.
    package let actions: [JSONValue]

    /// The Event object for the event that triggered the notification.
    package let event: ReceivedEvent

    /// The profile tag of the rule that matched this event.
    package let profileTag: String?

    /// Indicates whether the user has sent a read receipt indicating that they have read this message.
    package let read: Bool

    /// The ID of the room in which the event was posted.
    package let roomId: RoomId

    /// The unix timestamp at which the event notification was sent, in milliseconds.
    package let ts: Int64

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        actions: [JSONValue],
        event: ReceivedEvent,
        profileTag: String? = nil,
        read: Bool,
        roomId: RoomId,
        ts: Int64,
        extensions: JSONObject = JSONObject()
    ) {
        self.actions = actions
        self.event = event
        self.profileTag = profileTag
        self.read = read
        self.roomId = roomId
        self.ts = ts
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        actions = try json.decode([JSONValue].self, at: "actions")
        event = try json.decode(ReceivedEvent.self, at: "event")
        profileTag = try json.decodeOptional(String.self, at: "profile_tag")
        read = try json.decode(Bool.self, at: "read")
        roomId = try json.decode(RoomId.self, at: "room_id")
        ts = try json.decode(Int64.self, at: "ts")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "actions", value: actions.jsonValue()),
                JSONObject.Member(key: "event", value: event.jsonValue()),
                profileTag.map { JSONObject.Member(key: "profile_tag", value: $0.jsonValue()) },
                JSONObject.Member(key: "read", value: read.jsonValue()),
                JSONObject.Member(key: "room_id", value: roomId.jsonValue()),
                JSONObject.Member(key: "ts", value: ts.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["actions", "event", "profile_tag", "read", "room_id", "ts"]
}

/// A JSON object defined by the specification (GetNotificationsResponse).
package struct GetNotificationsResponse: JSONCodable, Equatable {
    /// The token to supply in the from param of the next /notifications request in order to request more
    /// events. If this is absent, there are no more results.
    package let nextToken: String?

    /// The list of events that triggered notifications.
    package let notifications: [GetNotificationsResponseNotifications]

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        nextToken: String? = nil,
        notifications: [GetNotificationsResponseNotifications],
        extensions: JSONObject = JSONObject()
    ) {
        self.nextToken = nextToken
        self.notifications = notifications
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        nextToken = try json.decodeOptional(String.self, at: "next_token")
        notifications = try json.decode([GetNotificationsResponseNotifications].self, at: "notifications")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                nextToken.map { JSONObject.Member(key: "next_token", value: $0.jsonValue()) },
                JSONObject.Member(key: "notifications", value: notifications.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["next_token", "notifications"]
}
