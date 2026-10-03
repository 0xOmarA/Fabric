package import FabricCore
package import FabricJSON
package import FabricProtocol

/// Perform a server-side search.
///
/// `POST /_matrix/client/v3/search`
package struct Search: SpecEndpoint, ReadEndpoint, Equatable {
    /// The decoded success response.
    package typealias Response = SearchResponse
    /// The operation.
    package static let operation = OperationID.search
    /// The HTTP method.
    package static let method = HTTPMethod.post
    /// How the operation authenticates.
    package static let auth = AuthRequirement.accessToken
    /// What repeating the request does on the server.
    package static let effect = EffectClass.read
    /// The coordinator pool the request belongs to.
    package static let rateClass = RateClass.maintenance
    /// The prefix family of the path.
    package static let base = APIBase.clientV3
    /// The path template as the specification spells it, relative to the family prefix.
    package static let pathTemplate = "/search"

    /// The point to return events from. If given, this should be a next_batch result from a previous call to
    /// this endpoint.
    package let nextBatch: String?

    /// The JSON request body.
    package let request: SearchRequest

    /// Creates the request; a missing required parameter does not compile.
    package init(
        nextBatch: String? = nil,
        request: SearchRequest
    ) {
        self.nextBatch = nextBatch
        self.request = request
    }

    /// The path built from the stored parameters, with parameters percent-encoded when rendered.
    package var path: EndpointPath {
        EndpointPath(base: Self.base, segments: [.literal("search")])
    }

    /// The query items, formatted without a locale.
    package var query: [QueryItem] {
        ([
            nextBatch.map { QueryItem(name: "next_batch", value: $0) }
        ] as [QueryItem?]).compactMap(\.self)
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

/// This takes a filter.
package struct SearchRequestSearchCategoriesRoomEventsFilter: JSONCodable, Equatable {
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

/// Configures whether any context for the events returned are included in the response.
package struct SearchRequestSearchCategoriesRoomEventsEventContext: JSONCodable, Equatable {
    /// How many events before the result are returned. By default, this is 5.
    package let beforeLimit: Int64?

    /// How many events after the result are returned. By default, this is 5.
    package let afterLimit: Int64?

    /// Requests that the server returns the historic profile information for the users that sent the events
    /// that were returned. By default, this is false.
    package let includeProfile: Bool?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        beforeLimit: Int64? = nil,
        afterLimit: Int64? = nil,
        includeProfile: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.beforeLimit = beforeLimit
        self.afterLimit = afterLimit
        self.includeProfile = includeProfile
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        beforeLimit = try json.decodeOptional(Int64.self, at: "before_limit")
        afterLimit = try json.decodeOptional(Int64.self, at: "after_limit")
        includeProfile = try json.decodeOptional(Bool.self, at: "include_profile")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                beforeLimit.map { JSONObject.Member(key: "before_limit", value: $0.jsonValue()) },
                afterLimit.map { JSONObject.Member(key: "after_limit", value: $0.jsonValue()) },
                includeProfile.map { JSONObject.Member(key: "include_profile", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["before_limit", "after_limit", "include_profile"]
}

/// Configuration for group.
package struct SearchRequestSearchCategoriesRoomEventsGroupingsGroupBy: JSONCodable, Equatable {
    /// Key that defines the group.
    package let key: SearchRequestSearchCategoriesRoomEventsGroupingsGroupByKey?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        key: SearchRequestSearchCategoriesRoomEventsGroupingsGroupByKey? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.key = key
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        key = try json.decodeOptional(SearchRequestSearchCategoriesRoomEventsGroupingsGroupByKey.self, at: "key")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                key.map { JSONObject.Member(key: "key", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["key"]
}

/// Requests that the server partitions the result set based on the provided list of keys.
package struct SearchRequestSearchCategoriesRoomEventsGroupings: JSONCodable, Equatable {
    /// List of groups to request.
    package let groupBy: [SearchRequestSearchCategoriesRoomEventsGroupingsGroupBy]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        groupBy: [SearchRequestSearchCategoriesRoomEventsGroupingsGroupBy]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.groupBy = groupBy
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        groupBy = try json.decodeOptional([SearchRequestSearchCategoriesRoomEventsGroupingsGroupBy].self, at: "group_by")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                groupBy.map { JSONObject.Member(key: "group_by", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["group_by"]
}

/// Mapping of category name to search criteria.
package struct SearchRequestSearchCategoriesRoomEvents: JSONCodable, Equatable {
    /// The string to search events for
    package let searchTerm: String

    /// The keys to search. Defaults to all.
    package let keys: [SearchRequestSearchCategoriesRoomEventsKeys]?

    /// This takes a filter.
    package let filter: SearchRequestSearchCategoriesRoomEventsFilter?

    /// The order in which to search for results. By default, this is "rank".
    package let orderBy: SearchRequestSearchCategoriesRoomEventsOrderBy?

    /// Configures whether any context for the events returned are included in the response.
    package let eventContext: SearchRequestSearchCategoriesRoomEventsEventContext?

    /// Requests the server return the current state for each room returned.
    package let includeState: Bool?

    /// Requests that the server partitions the result set based on the provided list of keys.
    package let groupings: SearchRequestSearchCategoriesRoomEventsGroupings?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        searchTerm: String,
        keys: [SearchRequestSearchCategoriesRoomEventsKeys]? = nil,
        filter: SearchRequestSearchCategoriesRoomEventsFilter? = nil,
        orderBy: SearchRequestSearchCategoriesRoomEventsOrderBy? = nil,
        eventContext: SearchRequestSearchCategoriesRoomEventsEventContext? = nil,
        includeState: Bool? = nil,
        groupings: SearchRequestSearchCategoriesRoomEventsGroupings? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.searchTerm = searchTerm
        self.keys = keys
        self.filter = filter
        self.orderBy = orderBy
        self.eventContext = eventContext
        self.includeState = includeState
        self.groupings = groupings
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        searchTerm = try json.decode(String.self, at: "search_term")
        keys = try json.decodeOptional([SearchRequestSearchCategoriesRoomEventsKeys].self, at: "keys")
        filter = try json.decodeOptional(SearchRequestSearchCategoriesRoomEventsFilter.self, at: "filter")
        orderBy = try json.decodeOptional(SearchRequestSearchCategoriesRoomEventsOrderBy.self, at: "order_by")
        eventContext = try json.decodeOptional(SearchRequestSearchCategoriesRoomEventsEventContext.self, at: "event_context")
        includeState = try json.decodeOptional(Bool.self, at: "include_state")
        groupings = try json.decodeOptional(SearchRequestSearchCategoriesRoomEventsGroupings.self, at: "groupings")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "search_term", value: searchTerm.jsonValue()),
                keys.map { JSONObject.Member(key: "keys", value: $0.jsonValue()) },
                filter.map { JSONObject.Member(key: "filter", value: $0.jsonValue()) },
                orderBy.map { JSONObject.Member(key: "order_by", value: $0.jsonValue()) },
                eventContext.map { JSONObject.Member(key: "event_context", value: $0.jsonValue()) },
                includeState.map { JSONObject.Member(key: "include_state", value: $0.jsonValue()) },
                groupings.map { JSONObject.Member(key: "groupings", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["search_term", "keys", "filter", "order_by", "event_context", "include_state", "groupings"]
}

/// Describes which categories to search in and their criteria.
package struct SearchRequestSearchCategories: JSONCodable, Equatable {
    /// Mapping of category name to search criteria.
    package let roomEvents: SearchRequestSearchCategoriesRoomEvents?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        roomEvents: SearchRequestSearchCategoriesRoomEvents? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.roomEvents = roomEvents
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        roomEvents = try json.decodeOptional(SearchRequestSearchCategoriesRoomEvents.self, at: "room_events")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                roomEvents.map { JSONObject.Member(key: "room_events", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["room_events"]
}

/// A JSON object defined by the specification (SearchRequest).
package struct SearchRequest: JSONCodable, Equatable {
    /// Describes which categories to search in and their criteria.
    package let searchCategories: SearchRequestSearchCategories

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        searchCategories: SearchRequestSearchCategories,
        extensions: JSONObject = JSONObject()
    ) {
        self.searchCategories = searchCategories
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        searchCategories = try json.decode(SearchRequestSearchCategories.self, at: "search_categories")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "search_categories", value: searchCategories.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["search_categories"]
}

/// A JSON object defined by the specification
/// (SearchResponseSearchCategoriesRoomEventsResultsContextProfileInfoValue).
package struct SearchResponseSearchCategoriesRoomEventsResultsContextProfileInfoValue: JSONCodable, Equatable {
    /// The displayname member.
    package let displayname: String?

    /// The avatar_url member.
    package let avatarUrl: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        displayname: String? = nil,
        avatarUrl: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.displayname = displayname
        self.avatarUrl = avatarUrl
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        displayname = try json.decodeOptional(String.self, at: "displayname")
        avatarUrl = try json.decodeOptional(String.self, at: "avatar_url")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                displayname.map { JSONObject.Member(key: "displayname", value: $0.jsonValue()) },
                avatarUrl.map { JSONObject.Member(key: "avatar_url", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["displayname", "avatar_url"]
}

/// Context for result, if requested.
package struct SearchResponseSearchCategoriesRoomEventsResultsContext: JSONCodable, Equatable {
    /// Pagination token for the start of the chunk
    package let start: String?

    /// Pagination token for the end of the chunk
    package let end: String?

    /// The historic profile information of the users that sent the events returned.
    package let profileInfo: JSONMap<SearchResponseSearchCategoriesRoomEventsResultsContextProfileInfoValue>?

    /// Events just before the result.
    package let eventsBefore: [ReceivedEvent]?

    /// Events just after the result.
    package let eventsAfter: [ReceivedEvent]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        start: String? = nil,
        end: String? = nil,
        profileInfo: JSONMap<SearchResponseSearchCategoriesRoomEventsResultsContextProfileInfoValue>? = nil,
        eventsBefore: [ReceivedEvent]? = nil,
        eventsAfter: [ReceivedEvent]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.start = start
        self.end = end
        self.profileInfo = profileInfo
        self.eventsBefore = eventsBefore
        self.eventsAfter = eventsAfter
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        start = try json.decodeOptional(String.self, at: "start")
        end = try json.decodeOptional(String.self, at: "end")
        profileInfo = try json.decodeOptional(JSONMap<SearchResponseSearchCategoriesRoomEventsResultsContextProfileInfoValue>.self, at: "profile_info")
        eventsBefore = try json.decodeOptional([ReceivedEvent].self, at: "events_before")
        eventsAfter = try json.decodeOptional([ReceivedEvent].self, at: "events_after")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                start.map { JSONObject.Member(key: "start", value: $0.jsonValue()) },
                end.map { JSONObject.Member(key: "end", value: $0.jsonValue()) },
                profileInfo.map { JSONObject.Member(key: "profile_info", value: $0.jsonValue()) },
                eventsBefore.map { JSONObject.Member(key: "events_before", value: $0.jsonValue()) },
                eventsAfter.map { JSONObject.Member(key: "events_after", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["start", "end", "profile_info", "events_before", "events_after"]
}

/// The result object.
package struct SearchResponseSearchCategoriesRoomEventsResults: JSONCodable, Equatable {
    /// A number that describes how closely this result matches the search. Higher is closer.
    package let rank: JSONValue?

    /// The event that matched.
    package let result: ReceivedEvent?

    /// Context for result, if requested.
    package let context: SearchResponseSearchCategoriesRoomEventsResultsContext?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        rank: JSONValue? = nil,
        result: ReceivedEvent? = nil,
        context: SearchResponseSearchCategoriesRoomEventsResultsContext? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.rank = rank
        self.result = result
        self.context = context
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        rank = try json.decodeOptional(JSONValue.self, at: "rank")
        result = try json.decodeOptional(ReceivedEvent.self, at: "result")
        context = try json.decodeOptional(SearchResponseSearchCategoriesRoomEventsResultsContext.self, at: "context")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                rank.map { JSONObject.Member(key: "rank", value: $0.jsonValue()) },
                result.map { JSONObject.Member(key: "result", value: $0.jsonValue()) },
                context.map { JSONObject.Member(key: "context", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["rank", "result", "context"]
}

/// The results for a particular group value.
package struct SearchResponseSearchCategoriesRoomEventsGroupsValueValue: JSONCodable, Equatable {
    /// Token that can be used to get the next batch of results in the group, by passing as the next_batch
    /// parameter to the next call. If this field is absent, there are no more results in this group.
    package let nextBatch: String?

    /// Key that can be used to order different groups.
    package let order: Int64?

    /// Which results are in this group.
    package let results: [String]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        nextBatch: String? = nil,
        order: Int64? = nil,
        results: [String]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.nextBatch = nextBatch
        self.order = order
        self.results = results
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        order = try json.decodeOptional(Int64.self, at: "order")
        results = try json.decodeOptional([String].self, at: "results")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
                order.map { JSONObject.Member(key: "order", value: $0.jsonValue()) },
                results.map { JSONObject.Member(key: "results", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["next_batch", "order", "results"]
}

/// Mapping of category name to search criteria.
package struct SearchResponseSearchCategoriesRoomEvents: JSONCodable, Equatable {
    /// An approximate count of the total number of results found.
    package let count: Int64?

    /// List of words which should be highlighted, useful for stemming which may change the query terms.
    package let highlights: [String]?

    /// List of results in the requested order.
    package let results: [SearchResponseSearchCategoriesRoomEventsResults]?

    /// The current state for every room in the results. This is included if the request had the include_state
    /// key set with a value of true.
    package let state: JSONMap<[ReceivedEvent]>?

    /// Any groups that were requested.
    package let groups: JSONMap<JSONMap<SearchResponseSearchCategoriesRoomEventsGroupsValueValue>>?

    /// Token that can be used to get the next batch of results, by passing as the next_batch parameter to the
    /// next call. If this field is absent, there are no more results.
    package let nextBatch: String?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        count: Int64? = nil,
        highlights: [String]? = nil,
        results: [SearchResponseSearchCategoriesRoomEventsResults]? = nil,
        state: JSONMap<[ReceivedEvent]>? = nil,
        groups: JSONMap<JSONMap<SearchResponseSearchCategoriesRoomEventsGroupsValueValue>>? = nil,
        nextBatch: String? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.count = count
        self.highlights = highlights
        self.results = results
        self.state = state
        self.groups = groups
        self.nextBatch = nextBatch
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        count = try json.decodeOptional(Int64.self, at: "count")
        highlights = try json.decodeOptional([String].self, at: "highlights")
        results = try json.decodeOptional([SearchResponseSearchCategoriesRoomEventsResults].self, at: "results")
        state = try json.decodeOptional(JSONMap<[ReceivedEvent]>.self, at: "state")
        groups = try json.decodeOptional(JSONMap<JSONMap<SearchResponseSearchCategoriesRoomEventsGroupsValueValue>>.self, at: "groups")
        nextBatch = try json.decodeOptional(String.self, at: "next_batch")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                count.map { JSONObject.Member(key: "count", value: $0.jsonValue()) },
                highlights.map { JSONObject.Member(key: "highlights", value: $0.jsonValue()) },
                results.map { JSONObject.Member(key: "results", value: $0.jsonValue()) },
                state.map { JSONObject.Member(key: "state", value: $0.jsonValue()) },
                groups.map { JSONObject.Member(key: "groups", value: $0.jsonValue()) },
                nextBatch.map { JSONObject.Member(key: "next_batch", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["count", "highlights", "results", "state", "groups", "next_batch"]
}

/// Describes which categories to search in and their criteria.
package struct SearchResponseSearchCategories: JSONCodable, Equatable {
    /// Mapping of category name to search criteria.
    package let roomEvents: SearchResponseSearchCategoriesRoomEvents?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        roomEvents: SearchResponseSearchCategoriesRoomEvents? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.roomEvents = roomEvents
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        roomEvents = try json.decodeOptional(SearchResponseSearchCategoriesRoomEvents.self, at: "room_events")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                roomEvents.map { JSONObject.Member(key: "room_events", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["room_events"]
}

/// A JSON object defined by the specification (SearchResponse).
package struct SearchResponse: JSONCodable, Equatable {
    /// Describes which categories to search in and their criteria.
    package let searchCategories: SearchResponseSearchCategories

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        searchCategories: SearchResponseSearchCategories,
        extensions: JSONObject = JSONObject()
    ) {
        self.searchCategories = searchCategories
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        searchCategories = try json.decode(SearchResponseSearchCategories.self, at: "search_categories")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "search_categories", value: searchCategories.jsonValue()),
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["search_categories"]
}

/// The values of the SearchRequestSearchCategoriesRoomEventsKeys field; other values are kept verbatim.
package enum SearchRequestSearchCategoriesRoomEventsKeys: OpenStringEnum {
    /// `content.body`.
    case contentBody
    /// `content.name`.
    case contentName
    /// `content.topic`.
    case contentTopic
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [SearchRequestSearchCategoriesRoomEventsKeys] { [.contentBody, .contentName, .contentTopic] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .contentBody: "content.body"
        case .contentName: "content.name"
        case .contentTopic: "content.topic"
        case .unknown(let value): value
        }
    }
}

/// The order in which to search for results. By default, this is "rank".
package enum SearchRequestSearchCategoriesRoomEventsOrderBy: OpenStringEnum {
    /// `recent`.
    case recent
    /// `rank`.
    case rank
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [SearchRequestSearchCategoriesRoomEventsOrderBy] { [.recent, .rank] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .recent: "recent"
        case .rank: "rank"
        case .unknown(let value): value
        }
    }
}

/// Key that defines the group.
package enum SearchRequestSearchCategoriesRoomEventsGroupingsGroupByKey: OpenStringEnum {
    /// `room_id`.
    case roomId
    /// `sender`.
    case sender
    /// A value this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [SearchRequestSearchCategoriesRoomEventsGroupingsGroupByKey] { [.roomId, .sender] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .roomId: "room_id"
        case .sender: "sender"
        case .unknown(let value): value
        }
    }
}
