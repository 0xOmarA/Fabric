package import FabricCore
package import FabricJSON

/// The content of an `m.room.join_rules` state event.
package struct JoinRulesContent: JSONCodable, Sendable, Hashable {
    /// The join rule.
    package var joinRule: JoinRule
    /// The conditions of a restricted or knock-restricted room.
    package var allow: [AllowCondition]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A join-rules content.
    package init(joinRule: JoinRule, allow: [AllowCondition]? = nil, extensions: JSONObject = JSONObject()) {
        self.joinRule = joinRule
        self.allow = allow
        self.extensions = extensions
    }

    /// Decodes a join-rules content; a missing `join_rule` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        joinRule = try fields.required("join_rule", as: JoinRule.self)
        allow = fields.lenient("allow", as: [AllowCondition].self)
        extensions = try fields.extensions()
    }

    /// Encodes the join-rules content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("join_rule", joinRule)
        writer.writeIfPresent("allow", allow)
        return writer.finish(extensions: extensions)
    }
}

/// One condition of a restricted join rule.
package struct AllowCondition: JSONCodable, Sendable, Hashable {
    /// The kind of condition.
    package var type: AllowConditionType
    /// The room whose membership satisfies an `m.room_membership` condition.
    package var roomId: RoomId?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A condition.
    package init(type: AllowConditionType, roomId: RoomId? = nil, extensions: JSONObject = JSONObject()) {
        self.type = type
        self.roomId = roomId
        self.extensions = extensions
    }

    /// Decodes a condition; `type` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        type = try fields.required("type", as: AllowConditionType.self)
        roomId = fields.lenient("room_id", as: RoomId.self)
        extensions = try fields.extensions()
    }

    /// Encodes the condition.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("type", type)
        writer.writeIfPresent("room_id", roomId)
        return writer.finish(extensions: extensions)
    }
}

/// The `type` of an allow condition.
package enum AllowConditionType: OpenStringEnum {
    /// `m.room_membership`: membership of another room.
    case roomMembership
    /// A condition type a later spec adds.
    case unknown(String)

    /// The known condition types.
    package static var knownCases: [AllowConditionType] { [.roomMembership] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .roomMembership: "m.room_membership"
        case .unknown(let value): value
        }
    }
}

/// A `join_rule` value.
package enum JoinRule: OpenStringEnum {
    /// `public`.
    case `public`
    /// `knock`.
    case knock
    /// `invite`.
    case invite
    /// `private`, reserved by the spec.
    case `private`
    /// `restricted`.
    case restricted
    /// `knock_restricted`.
    case knockRestricted
    /// A join rule a later spec adds.
    case unknown(String)

    /// The known join rules.
    package static var knownCases: [JoinRule] {
        [.public, .knock, .invite, .private, .restricted, .knockRestricted]
    }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .public: "public"
        case .knock: "knock"
        case .invite: "invite"
        case .private: "private"
        case .restricted: "restricted"
        case .knockRestricted: "knock_restricted"
        case .unknown(let value): value
        }
    }
}

/// The content of an `m.room.history_visibility` state event.
package struct HistoryVisibilityContent: JSONCodable, Sendable, Hashable {
    /// Who can see the history, and from when.
    package var historyVisibility: HistoryVisibility
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A history-visibility content.
    package init(historyVisibility: HistoryVisibility, extensions: JSONObject = JSONObject()) {
        self.historyVisibility = historyVisibility
        self.extensions = extensions
    }

    /// Decodes the content; a missing `history_visibility` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        historyVisibility = try fields.required("history_visibility", as: HistoryVisibility.self)
        extensions = try fields.extensions()
    }

    /// Encodes the content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("history_visibility", historyVisibility)
        return writer.finish(extensions: extensions)
    }
}

/// A `history_visibility` value.
package enum HistoryVisibility: OpenStringEnum {
    /// `invited`.
    case invited
    /// `joined`.
    case joined
    /// `shared`.
    case shared
    /// `world_readable`.
    case worldReadable
    /// A value a later spec adds.
    case unknown(String)

    /// The known visibilities.
    package static var knownCases: [HistoryVisibility] { [.invited, .joined, .shared, .worldReadable] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .invited: "invited"
        case .joined: "joined"
        case .shared: "shared"
        case .worldReadable: "world_readable"
        case .unknown(let value): value
        }
    }
}

/// The content of an `m.room.guest_access` state event.
package struct GuestAccessContent: JSONCodable, Sendable, Hashable {
    /// Whether guests may join.
    package var guestAccess: GuestAccess
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A guest-access content.
    package init(guestAccess: GuestAccess, extensions: JSONObject = JSONObject()) {
        self.guestAccess = guestAccess
        self.extensions = extensions
    }

    /// Decodes the content; a missing `guest_access` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        guestAccess = try fields.required("guest_access", as: GuestAccess.self)
        extensions = try fields.extensions()
    }

    /// Encodes the content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("guest_access", guestAccess)
        return writer.finish(extensions: extensions)
    }
}

/// A `guest_access` value.
package enum GuestAccess: OpenStringEnum {
    /// `can_join`.
    case canJoin
    /// `forbidden`.
    case forbidden
    /// A value a later spec adds.
    case unknown(String)

    /// The known values.
    package static var knownCases: [GuestAccess] { [.canJoin, .forbidden] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .canJoin: "can_join"
        case .forbidden: "forbidden"
        case .unknown(let value): value
        }
    }
}
