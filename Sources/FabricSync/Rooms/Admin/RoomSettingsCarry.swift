internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork

/// Whether the user has joined the successor of an upgraded room, as the migration's wait reads it.
enum SuccessorJoinState: Sendable, Hashable {
    /// The store shows the user joined.
    case joined
    /// The user is banned from the successor, so the migration can never run.
    case banned
    /// Not joined yet, or the room is not known yet.
    case notYet
}

/// The user's own membership of a successor room.
enum SuccessorJoin {
    /// The state of the user's membership of `room` in a snapshot or the writer's transaction.
    static func state<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure) -> SuccessorJoinState {
        guard case .interned(let nid) = try store.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store) else {
            return .notYet
        }
        switch meta.ownMembership {
        case .joined: return .joined
        case .banned: return .banned
        case .invited, .knocked, .left, .outsider: return .notYet
        }
    }
}

/// The settings of an upgraded room that move to its successor (DC 9.8), read from the account data the store
/// holds and turned into shared-document edits.
///
/// | Setting | Edit on the successor |
/// |---------|-----------------------|
/// | each `m.tag` tag with its order | `roomTags` add |
/// | the user's `override` or `room` push rule whose ID is the old room ID, with its conditions re-aimed at the new ID | `pushRule` add, then `setEnabled(disabled)` when the old rule was off |
/// | every `m.direct` entry that lists the old room | `direct` add |
///
/// A setting the store cannot read (a malformed document) is left behind rather than guessed.
enum RoomSettingsToCarry {
    /// The edits that carry `predecessor`'s settings to `successor`.
    static func read<Store: RoomStateQuerying & ~Copyable>(from predecessor: RoomId, to successor: RoomId, in store: borrowing Store)
        throws(StoreFailure) -> [KeyedDocumentEdit]
    {
        var edits = try tags(from: predecessor, to: successor, in: store)
        edits += try rules(from: predecessor, to: successor, in: store)
        edits += try directEntries(from: predecessor, to: successor, in: store)
        return edits
    }

    /// One `roomTags` add per tag of the old room.
    private static func tags<Store: RoomStateQuerying & ~Copyable>(from predecessor: RoomId, to successor: RoomId, in store: borrowing Store)
        throws(StoreFailure) -> [KeyedDocumentEdit]
    {
        guard case .interned(let nid) = try store.lookup(predecessor),
            let bytes = try store.query(RoomAccountDataQuery.content, Parameters(nid, "m.tag")).first,
            let content = try? TagContent(json: JSONDocument.parse(bytes).root)
        else {
            return []
        }
        return (content.tags ?? []).compactMap { tag in
            let order = tag.order.flatMap { try? TagOrder($0) }
            return try? KeyedDocumentEdit(.roomTags(successor, .add(tag.name, order)))
        }
    }

    /// One `pushRule` add per user-defined `override` or `room` rule named by the old room ID.
    private static func rules<Store: RoomStateQuerying & ~Copyable>(from predecessor: RoomId, to successor: RoomId, in store: borrowing Store)
        throws(StoreFailure) -> [KeyedDocumentEdit]
    {
        guard let document = try RoomSettingsReading.globalContent("m.push_rules", in: store), let root = try? document.root.value(),
            case .object(let rules) = root, case .object(let global)? = rules["global"]
        else {
            return []
        }
        var edits: [KeyedDocumentEdit] = []
        for kind in [SharedDocumentKey.RuleKind.override, .room] {
            guard case .array(let listed)? = global[JSONKey(kind.rawValue)] else {
                continue
            }
            for case .object(let rule) in listed where rule["rule_id"] == .string(predecessor.rawValue) && rule["default"] != .bool(true) {
                edits += Self.edits(of: rule, kind: kind, from: predecessor, to: successor)
            }
        }
        return edits
    }

    /// The edits that create `rule` under the new room ID: its body, and its disabled state when it was off.
    private static func edits(
        of rule: JSONObject, kind: SharedDocumentKey.RuleKind, from predecessor: RoomId, to successor: RoomId
    ) -> [KeyedDocumentEdit] {
        guard case .array(let actions)? = rule["actions"] else {
            return []
        }
        var conditions: [JSONValue]?
        if case .array(let listed)? = rule["conditions"] {
            conditions = listed.map { retargeted($0, from: predecessor, to: successor) }
        }
        var pattern: String?
        if case .string(let text)? = rule["pattern"] {
            pattern = text
        }
        let target = PushRuleTarget(kind: kind, rule: SharedDocumentKey.RuleID(successor.rawValue))
        let body = PushRuleBody(actions: actions, conditions: conditions, pattern: pattern)
        var edits = [try? KeyedDocumentEdit(.pushRule(target, .add(body, .unspecified)))]
        if rule["enabled"] == .bool(false) {
            edits.append(try? KeyedDocumentEdit(.pushRule(target, .setEnabled(.disabled))))
        }
        return edits.compactMap { $0 }
    }

    /// `condition` with a `pattern` that is the old room ID aimed at the new one.
    private static func retargeted(_ condition: JSONValue, from predecessor: RoomId, to successor: RoomId) -> JSONValue {
        guard case .object(let object) = condition else {
            return condition
        }
        let members = object.members.map { member -> JSONObject.Member in
            guard member.key == "pattern", member.value == .string(predecessor.rawValue) else {
                return member
            }
            return JSONObject.Member(key: member.key, value: .string(successor.rawValue))
        }
        return .object(JSONObject(members: members))
    }

    /// One `direct` add per user whose `m.direct` entry lists the old room.
    private static func directEntries<Store: RoomStateQuerying & ~Copyable>(
        from predecessor: RoomId, to successor: RoomId, in store: borrowing Store
    ) throws(StoreFailure) -> [KeyedDocumentEdit] {
        try store.query(DirectUsersOfRoomQuery.users, predecessor.rawValue).compactMap { row in
            guard let user = try? UserId(row.key) else {
                return nil
            }
            return try? KeyedDocumentEdit(.direct(.add(user, successor)))
        }
    }
}

/// The users whose `m.direct` entry lists one room.
enum DirectUsersOfRoomQuery: StoreQuery {
    /// By room ID text.
    case users

    /// The room ID text.
    typealias Bindings = String
    /// One user key.
    typealias Row = DirectUserKeyRow

    /// The SQL.
    var sql: StaticString { "SELECT user_key FROM direct_entry WHERE room_key = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One `direct_entry.user_key`.
struct DirectUserKeyRow: Sendable, Equatable, SQLRowDecodable {
    /// The user ID text, as the document spells it.
    let key: String

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.text(0)
    }
}
