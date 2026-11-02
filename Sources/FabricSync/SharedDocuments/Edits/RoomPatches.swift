package import FabricCore
package import FabricJSON
package import FabricProtocol

/// An edit of `m.room.power_levels` (DC 13.3): one level, written as an integer; every untouched entry
/// keeps its original representation.
package enum PowerLevelPatch: Sendable, Hashable, JSONCodable {
    /// `users[user] = level`.
    case setUser(UserId, PowerLevel)
    /// `events[type] = level`.
    case setEvent(EventType, PowerLevel)
    /// A top-level default (`users_default`, `ban`, ...).
    case setDefault(PowerLevelDefault, PowerLevel)
    /// `notifications[key] = level`.
    case setNotification(NotificationPowerKey, PowerLevel)

    /// Decodes `[operation, target, level]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "powerLevelPatch")
        guard tagged.parts.count == 2 else {
            throw tagged.unknown()
        }
        let level = try PowerLevel(json: tagged.parts[1])
        switch tagged.tag {
        case "setUser": self = .setUser(try UserId(json: tagged.parts[0]), level)
        case "setEvent": self = .setEvent(try EventType(json: tagged.parts[0]), level)
        case "setDefault":
            guard let field = PowerLevelDefault(rawValue: try tagged.parts[0].string()) else {
                throw tagged.unknown()
            }
            self = .setDefault(field, level)
        case "setNotification": self = .setNotification(try NotificationPowerKey(json: tagged.parts[0]), level)
        default: throw tagged.unknown()
        }
    }

    /// Encodes `[operation, target, level]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .setUser(let user, let level): ["setUser", user.jsonValue(), level.jsonValue()]
        case .setEvent(let type, let level): ["setEvent", type.jsonValue(), level.jsonValue()]
        case .setDefault(let field, let level): ["setDefault", .string(field.rawValue), level.jsonValue()]
        case .setNotification(let key, let level): ["setNotification", key.jsonValue(), level.jsonValue()]
        }
    }
}

/// The top-level levels of `m.room.power_levels`, by wire name.
package enum PowerLevelDefault: String, Sendable, Hashable, CaseIterable {
    /// `users_default`.
    case usersDefault = "users_default"
    /// `events_default`.
    case eventsDefault = "events_default"
    /// `state_default`.
    case stateDefault = "state_default"
    /// `ban`.
    case ban
    /// `kick`.
    case kick
    /// `redact`.
    case redact
    /// `invite`.
    case invite

    /// The level the spec assumes when the key is absent.
    var specDefault: Int64 {
        switch self {
        case .usersDefault, .eventsDefault, .invite: 0
        case .stateDefault, .ban, .kick, .redact: 50
        }
    }
}

/// An edit of `m.room.pinned_events` (DC 13.3): order preserved, unknown entries kept.
package enum PinnedPatch: Sendable, Hashable, JSONCodable {
    /// Pins `event` at the end.
    case pin(EventId)
    /// Unpins every copy of `event`.
    case unpin(EventId)
    /// Moves a pinned `event`; an event that is no longer pinned fails the precondition.
    case move(EventId, PinPosition)

    /// Decodes `["pin" | "unpin", event]` or `["move", event, position]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "pinnedPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("pin", 1): self = .pin(try EventId(json: tagged.parts[0]))
        case ("unpin", 1): self = .unpin(try EventId(json: tagged.parts[0]))
        case ("move", 2): self = .move(try EventId(json: tagged.parts[0]), try PinPosition(json: tagged.parts[1]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .pin(let event): ["pin", event.jsonValue()]
        case .unpin(let event): ["unpin", event.jsonValue()]
        case .move(let event, let position): ["move", event.jsonValue(), position.jsonValue()]
        }
    }
}

/// Where a moved pin goes.
package enum PinPosition: Sendable, Hashable, JSONCodable {
    /// Right before another pinned event; a target that is no longer pinned fails the precondition.
    case before(EventId)
    /// At the end.
    case end

    /// Decodes `["before", event]` or `["end"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "pinPosition")
        switch (tagged.tag, tagged.parts.count) {
        case ("before", 1): self = .before(try EventId(json: tagged.parts[0]))
        case ("end", 0): self = .end
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .before(let event): ["before", event.jsonValue()]
        case .end: ["end"]
        }
    }
}

/// An edit of `m.room.server_acl` (DC 13.3): one pattern of one list, the touched list de-duplicated by exact
/// string, or `allow_ip_literals` with both lists untouched.
package enum ServerACLPatch: Sendable, Hashable, JSONCodable {
    /// Adds a pattern to `list`.
    case add(ACLList, ACLPattern)
    /// Removes every copy of a pattern from `list`.
    case remove(ACLList, ACLPattern)
    /// Sets `allow_ip_literals`.
    case setAllowIPLiterals(Bool)

    /// Decodes `["add" | "remove", list, pattern]` or `["setAllowIPLiterals", flag]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "serverACLPatch")
        if tagged.tag == "setAllowIPLiterals", tagged.parts.count == 1 {
            self = .setAllowIPLiterals(try tagged.parts[0].bool())
            return
        }
        guard tagged.parts.count == 2, let list = ACLList(rawValue: try tagged.parts[0].string()) else {
            throw tagged.unknown()
        }
        let pattern = try ACLPattern(json: tagged.parts[1])
        switch tagged.tag {
        case "add": self = .add(list, pattern)
        case "remove": self = .remove(list, pattern)
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .add(let list, let pattern): ["add", .string(list.rawValue), pattern.jsonValue()]
        case .remove(let list, let pattern): ["remove", .string(list.rawValue), pattern.jsonValue()]
        case .setAllowIPLiterals(let flag): ["setAllowIPLiterals", .bool(flag)]
        }
    }
}

/// The server a server ACL edit must keep in the room: the account's own (`m.room.server_acl.yaml`: "Failing to provide
/// an `allow` rule of some kind will prevent **all** servers from participating in the room, including the sender").
/// An edit whose result would not permit it fails, at submit time and again in the merge, which applies the patch to
/// the latest copy another admin may have narrowed meanwhile.
package struct ServerACLGuard: Sendable, Hashable {
    /// The server kept.
    package let server: ServerName

    /// A guard keeping `server`.
    package init(keeping server: ServerName) {
        self.server = server
    }
}

/// An edit of `m.room.canonical_alias` (DC 13.3): the main address and the alternatives, unknown keys and the order of
/// untouched alternatives kept, and one alias never both the main address and an alternative.
package enum CanonicalAliasPatch: Sendable, Hashable, JSONCodable {
    /// Makes `alias` the main address, removing it from the alternatives.
    case setMain(RoomAlias)
    /// Removes the main address.
    case clearMain
    /// Adds an alternative address at the end; the main address is never added.
    case addAlternative(RoomAlias)
    /// Removes every copy of an alternative address.
    case removeAlternative(RoomAlias)

    /// Decodes `["setMain" | "addAlternative" | "removeAlternative", alias]` or `["clearMain"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "canonicalAliasPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("setMain", 1): self = .setMain(try RoomAlias(json: tagged.parts[0]))
        case ("clearMain", 0): self = .clearMain
        case ("addAlternative", 1): self = .addAlternative(try RoomAlias(json: tagged.parts[0]))
        case ("removeAlternative", 1): self = .removeAlternative(try RoomAlias(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .setMain(let alias): ["setMain", alias.jsonValue()]
        case .clearMain: ["clearMain"]
        case .addAlternative(let alias): ["addAlternative", alias.jsonValue()]
        case .removeAlternative(let alias): ["removeAlternative", alias.jsonValue()]
        }
    }

    /// The alias the patch newly names in the event, which must point at the room (`_index.md`: "The aliases in the
    /// state event should point to the room ID they are published within"); none for a removal.
    package var named: RoomAlias? {
        switch self {
        case .setMain(let alias), .addAlternative(let alias): alias
        case .clearMain, .removeAlternative: nil
        }
    }
}

/// The two pattern lists of `m.room.server_acl`.
package enum ACLList: String, Sendable, Hashable {
    /// `allow`.
    case allow
    /// `deny`.
    case deny
}

/// An edit of one `m.space.child` event (one document per child state key, DC 13.3).
package enum SpaceChildPatch: Sendable, Hashable, JSONCodable {
    /// Lists the child with these fields; unknown keys are kept.
    case set(SpaceChildFields)
    /// Removes the child: the content becomes `{}`.
    case remove

    /// Decodes `["set", fields]` or `["remove"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "spaceChildPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("set", 1): self = .set(try SpaceChildFields(json: tagged.parts[0]))
        case ("remove", 0): self = .remove
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let fields): ["set", fields.jsonValue()]
        case .remove: ["remove"]
        }
    }
}

/// The fields of an `m.space.child` event Fabric sets.
package struct SpaceChildFields: Sendable, Hashable, JSONCodable {
    /// Servers to join through; never empty, because an empty `via` removes the child (spec).
    package let via: [ServerName]
    /// The ordering string, absent when the child has none.
    package let order: SpaceOrderString?
    /// Whether the child is suggested.
    package let suggestion: SpaceChildSuggestion

    /// Fields with a non-empty `via`.
    package init(via: [ServerName], order: SpaceOrderString?, suggestion: SpaceChildSuggestion) throws(DocumentValueError) {
        guard !via.isEmpty else {
            throw .outOfRange(.spaceChildVia)
        }
        self.via = via
        self.order = order
        self.suggestion = suggestion
    }

    /// Decodes `{via, order?, suggested}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let via = try json.decode([ServerName].self, at: "via")
        let order = try json["order"].map { view throws(JSONDecodingError) in
            guard let order = SpaceOrderString(try view.string()) else {
                throw TaggedJSON.violation(DocumentValueKind.spaceChildOrder.rawValue)
            }
            return order
        }
        let suggestion: SpaceChildSuggestion = try json.decode(Bool.self, at: "suggested") ? .suggested : .notSuggested
        do {
            try self.init(via: via, order: order, suggestion: suggestion)
        } catch {
            throw TaggedJSON.violation(error.valueName)
        }
    }

    /// Encodes `{via, order?, suggested}`.
    package func jsonValue() -> JSONValue {
        .object(
            JSONObject(
                members: [
                    JSONObject.Member(key: "via", value: .array(via.map { $0.jsonValue() })),
                    order.map { JSONObject.Member(key: "order", value: .string($0.rawValue)) },
                    JSONObject.Member(key: "suggested", value: .bool(suggestion == .suggested)),
                ].compactMap { $0 }))
    }
}

/// Whether a space child is suggested (`m.space.child`'s `suggested`, false when absent).
package enum SpaceChildSuggestion: Sendable, Hashable {
    /// `suggested: true`.
    case suggested
    /// `suggested: false` or absent.
    case notSuggested
}

/// An edit of one `m.space.parent` event (one document per parent state key in the child room, DC 13.3): the child's
/// claim that a space contains it (`m.space.parent.yaml`).
package enum SpaceParentPatch: Sendable, Hashable, JSONCodable {
    /// Names the parent with these fields; unknown keys are kept.
    case set(SpaceParentFields)
    /// Removes the claim: the content becomes `{}`.
    case remove

    /// Decodes `["set", fields]` or `["remove"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "spaceParentPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("set", 1): self = .set(try SpaceParentFields(json: tagged.parts[0]))
        case ("remove", 0): self = .remove
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let fields): ["set", fields.jsonValue()]
        case .remove: ["remove"]
        }
    }
}

/// The fields of an `m.space.parent` event Fabric sets.
package struct SpaceParentFields: Sendable, Hashable, JSONCodable {
    /// Servers to join the parent through; never empty, because without `via` "the room is not considered to be part of
    /// the parent space" (`m.space.parent.yaml`).
    package let via: [ServerName]
    /// Whether the parent is the room's primary one (`canonical`); written only when true, and an existing `canonical`
    /// is removed when false, since only one canonical parent should exist (`spaces.md`).
    package let canonical: SpaceParentRank

    /// Fields with a non-empty `via`.
    package init(via: [ServerName], canonical: SpaceParentRank) throws(DocumentValueError) {
        guard !via.isEmpty else {
            throw .outOfRange(.spaceParentVia)
        }
        self.via = via
        self.canonical = canonical
    }

    /// Decodes `{via, canonical}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let via = try json.decode([ServerName].self, at: "via")
        let rank: SpaceParentRank = try json.decode(Bool.self, at: "canonical") ? .canonical : .secondary
        do {
            try self.init(via: via, canonical: rank)
        } catch {
            throw TaggedJSON.violation(error.valueName)
        }
    }

    /// Encodes `{via, canonical}`.
    package func jsonValue() -> JSONValue {
        .object(
            JSONObject(members: [
                JSONObject.Member(key: "via", value: .array(via.map { $0.jsonValue() })),
                JSONObject.Member(key: "canonical", value: .bool(canonical == .canonical)),
            ]))
    }
}

/// Whether a space parent is the room's canonical one.
package enum SpaceParentRank: Sendable, Hashable {
    /// `canonical: true`.
    case canonical
    /// No `canonical`, or `false`.
    case secondary
}

/// An edit of `m.room.topic` (spec `m.room.topic`): the plain topic, mirrored into `m.topic`'s plain text
/// representation, every other key kept.
package enum TopicPatch: Sendable, Hashable, JSONCodable {
    /// Sets the topic text; an empty text unsets the topic (spec).
    case set(String)

    /// Decodes `["set", text]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "topicPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("set", 1): self = .set(try tagged.parts[0].string())
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["set", text]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let text): ["set", .string(text)]
        }
    }
}

/// An edit of a room's tags (per-tag endpoints, DC 13.3).
package enum TagPatch: Sendable, Hashable, JSONCodable {
    /// Tags the room, with an order or none; the tag's unknown keys are kept.
    case add(TagName, TagOrder?)
    /// Removes the tag.
    case remove(TagName)

    /// Decodes `["add", tag, order | null]` or `["remove", tag]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "tagPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("add", 2):
            let order = tagged.parts[1].isNull ? nil : try TagOrder(json: tagged.parts[1])
            self = .add(try TagName(json: tagged.parts[0]), order)
        case ("remove", 1):
            self = .remove(try TagName(json: tagged.parts[0]))
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .add(let tag, let order): ["add", tag.jsonValue(), order?.jsonValue() ?? .null]
        case .remove(let tag): ["remove", tag.jsonValue()]
        }
    }
}
