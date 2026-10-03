package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Upload a new filter.
///
/// `POST /_matrix/client/v3/user/{userId}/filter`
package struct DefineFilter: SpecEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = DefineFilterResponse
    /// The operation.
    package static let operation = OperationID.defineFilter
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
    package static let pathTemplate = "/user/{userId}/filter"

    /// The id of the user uploading the filter. The access token must be authorised to make requests for this
    /// user id.
    package let userId: UserId

    /// The JSON request body.
    package let request: DefineFilterRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        userId: UserId,
        request: DefineFilterRequest = DefineFilterRequest()
    ) {
        self.userId = userId
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(
            base: Self.base,
            segments: [
                .literal("user"),
                .parameter(userId.rawValue),
                .literal("filter"),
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

/// The presence updates to include.
package struct DefineFilterRequestPresence: JSONCodable, Equatable {
    /// The maximum number of events to return, must be an integer greater than 0.
    package let limit: Int64?

    /// A list of sender IDs to exclude. If this list is absent then no senders are excluded. A matching
    /// sender will be excluded even if it is listed in the senders filter.
    package let notSenders: [UserId]?

    /// A list of event types to exclude. If this list is absent then no event types are excluded. A matching
    /// type will be excluded even if it is listed in the types filter. A * can be used as a wildcard to match
    /// any sequence of characters.
    package let notTypes: [String]?

    /// A list of senders IDs to include. If this list is absent then all senders are included.
    package let senders: [UserId]?

    /// A list of event types to include. If this list is absent then all event types are included. A * can be
    /// used as a wildcard to match any sequence of characters.
    package let types: [String]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        notSenders: [UserId]? = nil,
        notTypes: [String]? = nil,
        senders: [UserId]? = nil,
        types: [String]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.notSenders = notSenders
        self.notTypes = notTypes
        self.senders = senders
        self.types = types
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        notSenders = try json.decodeOptional([UserId].self, at: "not_senders")
        notTypes = try json.decodeOptional([String].self, at: "not_types")
        senders = try json.decodeOptional([UserId].self, at: "senders")
        types = try json.decodeOptional([String].self, at: "types")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                notSenders.map { JSONObject.Member(key: "not_senders", value: $0.jsonValue()) },
                notTypes.map { JSONObject.Member(key: "not_types", value: $0.jsonValue()) },
                senders.map { JSONObject.Member(key: "senders", value: $0.jsonValue()) },
                types.map { JSONObject.Member(key: "types", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "not_senders", "not_types", "senders", "types"]
}

/// The user account data that isn't associated with rooms to include.
package struct DefineFilterRequestAccountData: JSONCodable, Equatable {
    /// The maximum number of events to return, must be an integer greater than 0.
    package let limit: Int64?

    /// A list of sender IDs to exclude. If this list is absent then no senders are excluded. A matching
    /// sender will be excluded even if it is listed in the senders filter.
    package let notSenders: [UserId]?

    /// A list of event types to exclude. If this list is absent then no event types are excluded. A matching
    /// type will be excluded even if it is listed in the types filter. A * can be used as a wildcard to match
    /// any sequence of characters.
    package let notTypes: [String]?

    /// A list of senders IDs to include. If this list is absent then all senders are included.
    package let senders: [UserId]?

    /// A list of event types to include. If this list is absent then all event types are included. A * can be
    /// used as a wildcard to match any sequence of characters.
    package let types: [String]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        notSenders: [UserId]? = nil,
        notTypes: [String]? = nil,
        senders: [UserId]? = nil,
        types: [String]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.notSenders = notSenders
        self.notTypes = notTypes
        self.senders = senders
        self.types = types
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        notSenders = try json.decodeOptional([UserId].self, at: "not_senders")
        notTypes = try json.decodeOptional([String].self, at: "not_types")
        senders = try json.decodeOptional([UserId].self, at: "senders")
        types = try json.decodeOptional([String].self, at: "types")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                notSenders.map { JSONObject.Member(key: "not_senders", value: $0.jsonValue()) },
                notTypes.map { JSONObject.Member(key: "not_types", value: $0.jsonValue()) },
                senders.map { JSONObject.Member(key: "senders", value: $0.jsonValue()) },
                types.map { JSONObject.Member(key: "types", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "not_senders", "not_types", "senders", "types"]
}

/// The ephemeral events to include for rooms. These are the events that appear in the ephemeral property in
/// the /sync response.
package struct DefineFilterRequestRoomEphemeral: JSONCodable, Equatable {
    /// The maximum number of events to return, must be an integer greater than 0.
    package let limit: Int64?

    /// A list of sender IDs to exclude. If this list is absent then no senders are excluded. A matching
    /// sender will be excluded even if it is listed in the senders filter.
    package let notSenders: [UserId]?

    /// A list of event types to exclude. If this list is absent then no event types are excluded. A matching
    /// type will be excluded even if it is listed in the types filter. A * can be used as a wildcard to match
    /// any sequence of characters.
    package let notTypes: [String]?

    /// A list of senders IDs to include. If this list is absent then all senders are included.
    package let senders: [UserId]?

    /// A list of event types to include. If this list is absent then all event types are included. A * can be
    /// used as a wildcard to match any sequence of characters.
    package let types: [String]?

    /// If true, enables per-thread notification counts. Only applies to the /sync endpoint. Defaults to
    /// false.
    package let unreadThreadNotifications: Bool?

    /// If true, enables lazy-loading of membership events. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let lazyLoadMembers: Bool?

    /// If true, sends all membership events for all events, even if they have already been sent to the
    /// client. Does not apply unless lazy_load_members is true. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let includeRedundantMembers: Bool?

    /// A list of room IDs to exclude. If this list is absent then no rooms are excluded. A matching room will
    /// be excluded even if it is listed in the rooms filter.
    package let notRooms: [RoomId]?

    /// A list of room IDs to include. If this list is absent then all rooms are included.
    package let rooms: [RoomId]?

    /// If true, includes only events with a url key in their content. If false, excludes those events. If
    /// omitted, url key is not considered for filtering.
    package let containsUrl: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        notSenders: [UserId]? = nil,
        notTypes: [String]? = nil,
        senders: [UserId]? = nil,
        types: [String]? = nil,
        unreadThreadNotifications: Bool? = nil,
        lazyLoadMembers: Bool? = nil,
        includeRedundantMembers: Bool? = nil,
        notRooms: [RoomId]? = nil,
        rooms: [RoomId]? = nil,
        containsUrl: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.notSenders = notSenders
        self.notTypes = notTypes
        self.senders = senders
        self.types = types
        self.unreadThreadNotifications = unreadThreadNotifications
        self.lazyLoadMembers = lazyLoadMembers
        self.includeRedundantMembers = includeRedundantMembers
        self.notRooms = notRooms
        self.rooms = rooms
        self.containsUrl = containsUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        notSenders = try json.decodeOptional([UserId].self, at: "not_senders")
        notTypes = try json.decodeOptional([String].self, at: "not_types")
        senders = try json.decodeOptional([UserId].self, at: "senders")
        types = try json.decodeOptional([String].self, at: "types")
        unreadThreadNotifications = try json.decodeOptional(Bool.self, at: "unread_thread_notifications")
        lazyLoadMembers = try json.decodeOptional(Bool.self, at: "lazy_load_members")
        includeRedundantMembers = try json.decodeOptional(Bool.self, at: "include_redundant_members")
        notRooms = try json.decodeOptional([RoomId].self, at: "not_rooms")
        rooms = try json.decodeOptional([RoomId].self, at: "rooms")
        containsUrl = try json.decodeOptional(Bool.self, at: "contains_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                notSenders.map { JSONObject.Member(key: "not_senders", value: $0.jsonValue()) },
                notTypes.map { JSONObject.Member(key: "not_types", value: $0.jsonValue()) },
                senders.map { JSONObject.Member(key: "senders", value: $0.jsonValue()) },
                types.map { JSONObject.Member(key: "types", value: $0.jsonValue()) },
                unreadThreadNotifications.map { JSONObject.Member(key: "unread_thread_notifications", value: $0.jsonValue()) },
                lazyLoadMembers.map { JSONObject.Member(key: "lazy_load_members", value: $0.jsonValue()) },
                includeRedundantMembers.map { JSONObject.Member(key: "include_redundant_members", value: $0.jsonValue()) },
                notRooms.map { JSONObject.Member(key: "not_rooms", value: $0.jsonValue()) },
                rooms.map { JSONObject.Member(key: "rooms", value: $0.jsonValue()) },
                containsUrl.map { JSONObject.Member(key: "contains_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "not_senders", "not_types", "senders", "types", "unread_thread_notifications", "lazy_load_members", "include_redundant_members", "not_rooms", "rooms", "contains_url"]
}

/// The state events to include for rooms.
package struct DefineFilterRequestRoomState: JSONCodable, Equatable {
    /// The maximum number of events to return, must be an integer greater than 0.
    package let limit: Int64?

    /// A list of sender IDs to exclude. If this list is absent then no senders are excluded. A matching
    /// sender will be excluded even if it is listed in the senders filter.
    package let notSenders: [UserId]?

    /// A list of event types to exclude. If this list is absent then no event types are excluded. A matching
    /// type will be excluded even if it is listed in the types filter. A * can be used as a wildcard to match
    /// any sequence of characters.
    package let notTypes: [String]?

    /// A list of senders IDs to include. If this list is absent then all senders are included.
    package let senders: [UserId]?

    /// A list of event types to include. If this list is absent then all event types are included. A * can be
    /// used as a wildcard to match any sequence of characters.
    package let types: [String]?

    /// If true, enables per-thread notification counts. Only applies to the /sync endpoint. Defaults to
    /// false.
    package let unreadThreadNotifications: Bool?

    /// If true, enables lazy-loading of membership events. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let lazyLoadMembers: Bool?

    /// If true, sends all membership events for all events, even if they have already been sent to the
    /// client. Does not apply unless lazy_load_members is true. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let includeRedundantMembers: Bool?

    /// A list of room IDs to exclude. If this list is absent then no rooms are excluded. A matching room will
    /// be excluded even if it is listed in the rooms filter.
    package let notRooms: [RoomId]?

    /// A list of room IDs to include. If this list is absent then all rooms are included.
    package let rooms: [RoomId]?

    /// If true, includes only events with a url key in their content. If false, excludes those events. If
    /// omitted, url key is not considered for filtering.
    package let containsUrl: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        notSenders: [UserId]? = nil,
        notTypes: [String]? = nil,
        senders: [UserId]? = nil,
        types: [String]? = nil,
        unreadThreadNotifications: Bool? = nil,
        lazyLoadMembers: Bool? = nil,
        includeRedundantMembers: Bool? = nil,
        notRooms: [RoomId]? = nil,
        rooms: [RoomId]? = nil,
        containsUrl: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.notSenders = notSenders
        self.notTypes = notTypes
        self.senders = senders
        self.types = types
        self.unreadThreadNotifications = unreadThreadNotifications
        self.lazyLoadMembers = lazyLoadMembers
        self.includeRedundantMembers = includeRedundantMembers
        self.notRooms = notRooms
        self.rooms = rooms
        self.containsUrl = containsUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        notSenders = try json.decodeOptional([UserId].self, at: "not_senders")
        notTypes = try json.decodeOptional([String].self, at: "not_types")
        senders = try json.decodeOptional([UserId].self, at: "senders")
        types = try json.decodeOptional([String].self, at: "types")
        unreadThreadNotifications = try json.decodeOptional(Bool.self, at: "unread_thread_notifications")
        lazyLoadMembers = try json.decodeOptional(Bool.self, at: "lazy_load_members")
        includeRedundantMembers = try json.decodeOptional(Bool.self, at: "include_redundant_members")
        notRooms = try json.decodeOptional([RoomId].self, at: "not_rooms")
        rooms = try json.decodeOptional([RoomId].self, at: "rooms")
        containsUrl = try json.decodeOptional(Bool.self, at: "contains_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                notSenders.map { JSONObject.Member(key: "not_senders", value: $0.jsonValue()) },
                notTypes.map { JSONObject.Member(key: "not_types", value: $0.jsonValue()) },
                senders.map { JSONObject.Member(key: "senders", value: $0.jsonValue()) },
                types.map { JSONObject.Member(key: "types", value: $0.jsonValue()) },
                unreadThreadNotifications.map { JSONObject.Member(key: "unread_thread_notifications", value: $0.jsonValue()) },
                lazyLoadMembers.map { JSONObject.Member(key: "lazy_load_members", value: $0.jsonValue()) },
                includeRedundantMembers.map { JSONObject.Member(key: "include_redundant_members", value: $0.jsonValue()) },
                notRooms.map { JSONObject.Member(key: "not_rooms", value: $0.jsonValue()) },
                rooms.map { JSONObject.Member(key: "rooms", value: $0.jsonValue()) },
                containsUrl.map { JSONObject.Member(key: "contains_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "not_senders", "not_types", "senders", "types", "unread_thread_notifications", "lazy_load_members", "include_redundant_members", "not_rooms", "rooms", "contains_url"]
}

/// The message and state update events to include for rooms.
package struct DefineFilterRequestRoomTimeline: JSONCodable, Equatable {
    /// The maximum number of events to return, must be an integer greater than 0.
    package let limit: Int64?

    /// A list of sender IDs to exclude. If this list is absent then no senders are excluded. A matching
    /// sender will be excluded even if it is listed in the senders filter.
    package let notSenders: [UserId]?

    /// A list of event types to exclude. If this list is absent then no event types are excluded. A matching
    /// type will be excluded even if it is listed in the types filter. A * can be used as a wildcard to match
    /// any sequence of characters.
    package let notTypes: [String]?

    /// A list of senders IDs to include. If this list is absent then all senders are included.
    package let senders: [UserId]?

    /// A list of event types to include. If this list is absent then all event types are included. A * can be
    /// used as a wildcard to match any sequence of characters.
    package let types: [String]?

    /// If true, enables per-thread notification counts. Only applies to the /sync endpoint. Defaults to
    /// false.
    package let unreadThreadNotifications: Bool?

    /// If true, enables lazy-loading of membership events. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let lazyLoadMembers: Bool?

    /// If true, sends all membership events for all events, even if they have already been sent to the
    /// client. Does not apply unless lazy_load_members is true. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let includeRedundantMembers: Bool?

    /// A list of room IDs to exclude. If this list is absent then no rooms are excluded. A matching room will
    /// be excluded even if it is listed in the rooms filter.
    package let notRooms: [RoomId]?

    /// A list of room IDs to include. If this list is absent then all rooms are included.
    package let rooms: [RoomId]?

    /// If true, includes only events with a url key in their content. If false, excludes those events. If
    /// omitted, url key is not considered for filtering.
    package let containsUrl: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        notSenders: [UserId]? = nil,
        notTypes: [String]? = nil,
        senders: [UserId]? = nil,
        types: [String]? = nil,
        unreadThreadNotifications: Bool? = nil,
        lazyLoadMembers: Bool? = nil,
        includeRedundantMembers: Bool? = nil,
        notRooms: [RoomId]? = nil,
        rooms: [RoomId]? = nil,
        containsUrl: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.notSenders = notSenders
        self.notTypes = notTypes
        self.senders = senders
        self.types = types
        self.unreadThreadNotifications = unreadThreadNotifications
        self.lazyLoadMembers = lazyLoadMembers
        self.includeRedundantMembers = includeRedundantMembers
        self.notRooms = notRooms
        self.rooms = rooms
        self.containsUrl = containsUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        notSenders = try json.decodeOptional([UserId].self, at: "not_senders")
        notTypes = try json.decodeOptional([String].self, at: "not_types")
        senders = try json.decodeOptional([UserId].self, at: "senders")
        types = try json.decodeOptional([String].self, at: "types")
        unreadThreadNotifications = try json.decodeOptional(Bool.self, at: "unread_thread_notifications")
        lazyLoadMembers = try json.decodeOptional(Bool.self, at: "lazy_load_members")
        includeRedundantMembers = try json.decodeOptional(Bool.self, at: "include_redundant_members")
        notRooms = try json.decodeOptional([RoomId].self, at: "not_rooms")
        rooms = try json.decodeOptional([RoomId].self, at: "rooms")
        containsUrl = try json.decodeOptional(Bool.self, at: "contains_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                notSenders.map { JSONObject.Member(key: "not_senders", value: $0.jsonValue()) },
                notTypes.map { JSONObject.Member(key: "not_types", value: $0.jsonValue()) },
                senders.map { JSONObject.Member(key: "senders", value: $0.jsonValue()) },
                types.map { JSONObject.Member(key: "types", value: $0.jsonValue()) },
                unreadThreadNotifications.map { JSONObject.Member(key: "unread_thread_notifications", value: $0.jsonValue()) },
                lazyLoadMembers.map { JSONObject.Member(key: "lazy_load_members", value: $0.jsonValue()) },
                includeRedundantMembers.map { JSONObject.Member(key: "include_redundant_members", value: $0.jsonValue()) },
                notRooms.map { JSONObject.Member(key: "not_rooms", value: $0.jsonValue()) },
                rooms.map { JSONObject.Member(key: "rooms", value: $0.jsonValue()) },
                containsUrl.map { JSONObject.Member(key: "contains_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "not_senders", "not_types", "senders", "types", "unread_thread_notifications", "lazy_load_members", "include_redundant_members", "not_rooms", "rooms", "contains_url"]
}

/// The per user account data to include for rooms.
package struct DefineFilterRequestRoomAccountData: JSONCodable, Equatable {
    /// The maximum number of events to return, must be an integer greater than 0.
    package let limit: Int64?

    /// A list of sender IDs to exclude. If this list is absent then no senders are excluded. A matching
    /// sender will be excluded even if it is listed in the senders filter.
    package let notSenders: [UserId]?

    /// A list of event types to exclude. If this list is absent then no event types are excluded. A matching
    /// type will be excluded even if it is listed in the types filter. A * can be used as a wildcard to match
    /// any sequence of characters.
    package let notTypes: [String]?

    /// A list of senders IDs to include. If this list is absent then all senders are included.
    package let senders: [UserId]?

    /// A list of event types to include. If this list is absent then all event types are included. A * can be
    /// used as a wildcard to match any sequence of characters.
    package let types: [String]?

    /// If true, enables per-thread notification counts. Only applies to the /sync endpoint. Defaults to
    /// false.
    package let unreadThreadNotifications: Bool?

    /// If true, enables lazy-loading of membership events. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let lazyLoadMembers: Bool?

    /// If true, sends all membership events for all events, even if they have already been sent to the
    /// client. Does not apply unless lazy_load_members is true. See Lazy-loading room members for more
    /// information. Defaults to false.
    package let includeRedundantMembers: Bool?

    /// A list of room IDs to exclude. If this list is absent then no rooms are excluded. A matching room will
    /// be excluded even if it is listed in the rooms filter.
    package let notRooms: [RoomId]?

    /// A list of room IDs to include. If this list is absent then all rooms are included.
    package let rooms: [RoomId]?

    /// If true, includes only events with a url key in their content. If false, excludes those events. If
    /// omitted, url key is not considered for filtering.
    package let containsUrl: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        limit: Int64? = nil,
        notSenders: [UserId]? = nil,
        notTypes: [String]? = nil,
        senders: [UserId]? = nil,
        types: [String]? = nil,
        unreadThreadNotifications: Bool? = nil,
        lazyLoadMembers: Bool? = nil,
        includeRedundantMembers: Bool? = nil,
        notRooms: [RoomId]? = nil,
        rooms: [RoomId]? = nil,
        containsUrl: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.limit = limit
        self.notSenders = notSenders
        self.notTypes = notTypes
        self.senders = senders
        self.types = types
        self.unreadThreadNotifications = unreadThreadNotifications
        self.lazyLoadMembers = lazyLoadMembers
        self.includeRedundantMembers = includeRedundantMembers
        self.notRooms = notRooms
        self.rooms = rooms
        self.containsUrl = containsUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        limit = try json.decodeOptional(Int64.self, at: "limit")
        notSenders = try json.decodeOptional([UserId].self, at: "not_senders")
        notTypes = try json.decodeOptional([String].self, at: "not_types")
        senders = try json.decodeOptional([UserId].self, at: "senders")
        types = try json.decodeOptional([String].self, at: "types")
        unreadThreadNotifications = try json.decodeOptional(Bool.self, at: "unread_thread_notifications")
        lazyLoadMembers = try json.decodeOptional(Bool.self, at: "lazy_load_members")
        includeRedundantMembers = try json.decodeOptional(Bool.self, at: "include_redundant_members")
        notRooms = try json.decodeOptional([RoomId].self, at: "not_rooms")
        rooms = try json.decodeOptional([RoomId].self, at: "rooms")
        containsUrl = try json.decodeOptional(Bool.self, at: "contains_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                limit.map { JSONObject.Member(key: "limit", value: $0.jsonValue()) },
                notSenders.map { JSONObject.Member(key: "not_senders", value: $0.jsonValue()) },
                notTypes.map { JSONObject.Member(key: "not_types", value: $0.jsonValue()) },
                senders.map { JSONObject.Member(key: "senders", value: $0.jsonValue()) },
                types.map { JSONObject.Member(key: "types", value: $0.jsonValue()) },
                unreadThreadNotifications.map { JSONObject.Member(key: "unread_thread_notifications", value: $0.jsonValue()) },
                lazyLoadMembers.map { JSONObject.Member(key: "lazy_load_members", value: $0.jsonValue()) },
                includeRedundantMembers.map { JSONObject.Member(key: "include_redundant_members", value: $0.jsonValue()) },
                notRooms.map { JSONObject.Member(key: "not_rooms", value: $0.jsonValue()) },
                rooms.map { JSONObject.Member(key: "rooms", value: $0.jsonValue()) },
                containsUrl.map { JSONObject.Member(key: "contains_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["limit", "not_senders", "not_types", "senders", "types", "unread_thread_notifications", "lazy_load_members", "include_redundant_members", "not_rooms", "rooms", "contains_url"]
}

/// Filters to be applied to room data.
package struct DefineFilterRequestRoom: JSONCodable, Equatable {
    /// A list of room IDs to exclude. If this list is absent then no rooms are excluded. A matching room will
    /// be excluded even if it is listed in the rooms filter. This filter is applied before the filters in
    /// ephemeral, state, timeline or account_data
    package let notRooms: [RoomId]?

    /// A list of room IDs to include. If this list is absent then all rooms are included. This filter is
    /// applied before the filters in ephemeral, state, timeline or account_data
    package let rooms: [RoomId]?

    /// The ephemeral events to include for rooms. These are the events that appear in the ephemeral property
    /// in the /sync response.
    package let ephemeral: DefineFilterRequestRoomEphemeral?

    /// Include rooms that the user has left in the sync. Defaults to false.
    package let includeLeave: Bool?

    /// The state events to include for rooms.
    package let state: DefineFilterRequestRoomState?

    /// The message and state update events to include for rooms.
    package let timeline: DefineFilterRequestRoomTimeline?

    /// The per user account data to include for rooms.
    package let accountData: DefineFilterRequestRoomAccountData?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        notRooms: [RoomId]? = nil,
        rooms: [RoomId]? = nil,
        ephemeral: DefineFilterRequestRoomEphemeral? = nil,
        includeLeave: Bool? = nil,
        state: DefineFilterRequestRoomState? = nil,
        timeline: DefineFilterRequestRoomTimeline? = nil,
        accountData: DefineFilterRequestRoomAccountData? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.notRooms = notRooms
        self.rooms = rooms
        self.ephemeral = ephemeral
        self.includeLeave = includeLeave
        self.state = state
        self.timeline = timeline
        self.accountData = accountData
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        notRooms = try json.decodeOptional([RoomId].self, at: "not_rooms")
        rooms = try json.decodeOptional([RoomId].self, at: "rooms")
        ephemeral = try json.decodeOptional(DefineFilterRequestRoomEphemeral.self, at: "ephemeral")
        includeLeave = try json.decodeOptional(Bool.self, at: "include_leave")
        state = try json.decodeOptional(DefineFilterRequestRoomState.self, at: "state")
        timeline = try json.decodeOptional(DefineFilterRequestRoomTimeline.self, at: "timeline")
        accountData = try json.decodeOptional(DefineFilterRequestRoomAccountData.self, at: "account_data")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                notRooms.map { JSONObject.Member(key: "not_rooms", value: $0.jsonValue()) },
                rooms.map { JSONObject.Member(key: "rooms", value: $0.jsonValue()) },
                ephemeral.map { JSONObject.Member(key: "ephemeral", value: $0.jsonValue()) },
                includeLeave.map { JSONObject.Member(key: "include_leave", value: $0.jsonValue()) },
                state.map { JSONObject.Member(key: "state", value: $0.jsonValue()) },
                timeline.map { JSONObject.Member(key: "timeline", value: $0.jsonValue()) },
                accountData.map { JSONObject.Member(key: "account_data", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["not_rooms", "rooms", "ephemeral", "include_leave", "state", "timeline", "account_data"]
}

/// A JSON object defined by the specification (DefineFilterRequest).
package struct DefineFilterRequest: JSONCodable, Equatable {
    /// List of event fields to include. If this list is absent then all fields are included. The entries are
    /// dot-separated paths for each property to include. So ['content.body'] will include the body field of
    /// the content object. A server may include more fields than were requested.
    package let eventFields: [String]?

    /// The format to use for events. client will return the events in a format suitable for clients.
    /// federation will return the raw event as received over federation. The default is client.
    package let eventFormat: DefineFilterRequestEventFormat?

    /// The presence updates to include.
    package let presence: DefineFilterRequestPresence?

    /// The user account data that isn't associated with rooms to include.
    package let accountData: DefineFilterRequestAccountData?

    /// Filters to be applied to room data.
    package let room: DefineFilterRequestRoom?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        eventFields: [String]? = nil,
        eventFormat: DefineFilterRequestEventFormat? = nil,
        presence: DefineFilterRequestPresence? = nil,
        accountData: DefineFilterRequestAccountData? = nil,
        room: DefineFilterRequestRoom? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.eventFields = eventFields
        self.eventFormat = eventFormat
        self.presence = presence
        self.accountData = accountData
        self.room = room
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        eventFields = try json.decodeOptional([String].self, at: "event_fields")
        eventFormat = try json.decodeOptional(DefineFilterRequestEventFormat.self, at: "event_format")
        presence = try json.decodeOptional(DefineFilterRequestPresence.self, at: "presence")
        accountData = try json.decodeOptional(DefineFilterRequestAccountData.self, at: "account_data")
        room = try json.decodeOptional(DefineFilterRequestRoom.self, at: "room")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                eventFields.map { JSONObject.Member(key: "event_fields", value: $0.jsonValue()) },
                eventFormat.map { JSONObject.Member(key: "event_format", value: $0.jsonValue()) },
                presence.map { JSONObject.Member(key: "presence", value: $0.jsonValue()) },
                accountData.map { JSONObject.Member(key: "account_data", value: $0.jsonValue()) },
                room.map { JSONObject.Member(key: "room", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["event_fields", "event_format", "presence", "account_data", "room"]
}

/// A JSON object defined by the specification (DefineFilterResponse).
package struct DefineFilterResponse: JSONCodable, Equatable {
    /// The ID of the filter that was created. Cannot start with a { as this character is used to determine if
    /// the filter provided is inline JSON or a previously declared filter by homeservers on some APIs.
    package let filterId: String

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        filterId: String,
        extensions: JSONObject = JSONObject()
    ) {
        self.filterId = filterId
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        filterId = try json.decode(String.self, at: "filter_id")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "filter_id", value: filterId.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["filter_id"]
}

/// The format to use for events. client will return the events in a format suitable for clients. federation
/// will return the raw event as received over federation. The default is client.
package enum DefineFilterRequestEventFormat: OpenStringEnum {
    /// `client`.
    case client
    /// `federation`.
    case federation
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [DefineFilterRequestEventFormat] { [.client, .federation] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .client: "client"
        case .federation: "federation"
        case .unknown(let value): value
        }
    }
}
