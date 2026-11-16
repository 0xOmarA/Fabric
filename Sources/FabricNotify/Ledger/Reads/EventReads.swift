internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricSync

/// The ledger's reads of DC's event, relation and member tables inside the writer's transaction (the per-event
/// facts of DC 21.1's `LedgerReadModel`: sender, envelope, redaction state, thread assignment, relation,
/// effective content and sender label).
enum EventReads {
    /// The stored event, `nil` when the store does not hold it.
    static func event(_ event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> StoredEvent? {
        try txn.query(StoredEventQuery.byNid, event).first
    }

    /// The thread root of an event assigned to a thread; `nil` for main (thread roots belong to main) and for an
    /// assignment still waiting on its related event.
    static func threadRoot(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EventNid? {
        guard let row = try txn.query(EventThreadQuery.ofEvent, event).first, case .thread = row.kind else {
            return nil
        }
        return row.root
    }

    /// The valid `m.replace` target of an edit event.
    static func replacedEvent(by event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EventNid? {
        guard let row = try txn.query(RelationOfEventQuery.ofRelating, event).first, row.type == .replace, row.validity == .valid else {
            return nil
        }
        return row.target
    }

    /// The edit that currently gives an event its effective content, if any.
    static func latestEdit(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EventNid? {
        try txn.query(EffectiveEditQuery.ofEvent, event).first?.edit
    }

    /// The sender's label in a room (PN 1.7.10): the disambiguated display name DC computed, else, when the
    /// member list is partial and a sender lookup is pending, unknown (the notification shows the user ID and is
    /// updated when the lookup applies); else the user ID.
    static func senderLabel(room: RoomNid, sender: UserNid, senderId: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<SenderLabel>
    {
        if let name = try txn.query(MemberDisplayNameQuery.ofMember, Parameters(room, sender)).first {
            // A direct chat's sender titles its notification; a name that looks like someone else's the account knows
            // carries their user ID, as the room's own disambiguation would show it (hostile-input A8).
            if try isDirect(room: room, in: txn), case .interned(let roomId) = try txn.identifier(of: room),
                let shown = try LookAlikeNames.shownElsewhere(user: senderId, in: roomId, in: txn)
            {
                return .known(.name(shown))
            }
            return .known(.name(UserText(name)))
        }
        if let lookup = try txn.query(SenderLookupQuery.ofMember, Parameters(room, sender)).first, lookup == SenderLookupOutcome.pending.rawValue {
            return .unknown(.partialData)
        }
        return .known(.userId(senderId))
    }

    /// The room's label: its summary's display name, or the room ID before a summary exists.
    static func roomLabel(room: RoomNid, roomId: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomLabel {
        guard let row = try txn.query(SummaryNameQuery.ofRoom, room).first else {
            return RoomLabel(.roomId(roomId))
        }
        return RoomLabel(row.name)
    }

    /// The room's directness from its summary.
    static func isDirect(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try txn.query(SummaryNameQuery.ofRoom, room).first?.directness == .direct
    }

    /// The content of a room state event, `nil` when absent or invalid.
    static func stateContent(room: RoomNid, type: String, key: String, in txn: borrowing WriteTransaction) throws(StoreFailure) -> JSONDocument? {
        guard let row = try txn.query(StateEventRawQuery.byKey, Parameters(room, type, key)).first, row.validity == .valid else {
            return nil
        }
        return try? JSONDocument.parse(row.raw)
    }
}

/// One stored event's columns.
struct StoredEvent: Sendable, Equatable, SQLRowDecodable {
    /// The event.
    let nid: EventNid
    /// Its container room.
    let room: RoomNid
    /// The sender.
    let sender: UserNid
    /// The envelope type.
    let type: String
    /// The state key, for state events.
    let stateKey: String?
    /// Whether it was redacted.
    let redaction: RedactionState
    /// The exact received bytes.
    let raw: [UInt8]
    /// How it first reached the store.
    let firstArrival: Int64
    /// `origin_server_ts`.
    let originTimestamp: ServerInstant

    /// Decodes `event_nid, room_nid, sender_nid, type, state_key, redaction, raw, first_arrival, origin_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.eventNid(0)
        room = try row.roomNid(1)
        sender = try row.userNid(2)
        type = try row.text(3)
        stateKey = try row.optionalText(4)
        redaction = try row.code(RedactionState.self, 5)
        raw = try row.blob(6)
        firstArrival = try row.int64(7)
        originTimestamp = ServerInstant(milliseconds: try row.int64(8))
    }

    /// The parsed envelope, `nil` when the stored bytes do not parse (a malformed event is never evaluated).
    var envelope: JSONDocument? {
        try? JSONDocument.parse(raw)
    }
}

/// Reads one event.
enum StoredEventQuery: StoreQuery {
    /// By nid.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = StoredEvent

    /// The SQL.
    var sql: StaticString {
        "SELECT event_nid, room_nid, sender_nid, type, state_key, redaction, raw, first_arrival, origin_ts FROM event WHERE event_nid = ?1"
    }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per candidate.
    var heat: StatementHeat { .hot }
}

/// One `event_thread` row.
struct EventThreadRow: Sendable, Equatable, SQLRowDecodable {
    /// Main, thread or unresolved.
    let kind: ThreadAssignmentKind
    /// The root, for threads.
    let root: EventNid?

    /// Decodes `thread, root_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(ThreadAssignmentKind.self, 0)
        root = try row.optionalEventNid(1)
    }
}

/// Reads an event's thread assignment.
enum EventThreadQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = EventThreadRow

    /// The SQL.
    var sql: StaticString { "SELECT thread, root_nid FROM event_thread WHERE event_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per candidate.
    var heat: StatementHeat { .hot }
}

/// One relation row.
struct RelationOfEventRow: Sendable, Equatable, SQLRowDecodable {
    /// The target.
    let target: EventNid
    /// The relation type.
    let type: RelationType
    /// Whether it counts.
    let validity: RelationValidity

    /// Decodes `target_nid, rel_type, validity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        target = try row.eventNid(0)
        type = try row.code(RelationType.self, 1)
        validity = try row.code(RelationValidity.self, 2)
    }
}

/// Reads an event's relation.
enum RelationOfEventQuery: StoreQuery {
    /// By relating event.
    case ofRelating

    /// The relating event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = RelationOfEventRow

    /// The SQL.
    var sql: StaticString { "SELECT target_nid, rel_type, validity FROM event_relation WHERE relating_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per placed event.
    var heat: StatementHeat { .hot }
}

/// One `event_effective` row's edit.
struct EffectiveEditRow: Sendable, Equatable, SQLRowDecodable {
    /// The edit giving the effective content.
    let edit: EventNid?

    /// Decodes `edit_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        edit = try row.optionalEventNid(0)
    }
}

/// Reads an event's effective edit.
enum EffectiveEditQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = EffectiveEditRow

    /// The SQL.
    var sql: StaticString { "SELECT edit_nid FROM event_effective WHERE event_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per presented message.
    var heat: StatementHeat { .hot }
}

/// Reads a member's disambiguated display name.
enum MemberDisplayNameQuery: StoreQuery {
    /// By room and user.
    case ofMember

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT name FROM member_display WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per presented message.
    var heat: StatementHeat { .hot }
}

/// Reads a sender lookup's outcome.
enum SenderLookupQuery: StoreQuery {
    /// By room and user.
    case ofMember

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The outcome code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT outcome FROM sender_lookup WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per presented message without a display name.
    var heat: StatementHeat { .hot }
}

/// A room summary's name and directness.
struct SummaryNameRow: Sendable, Equatable, SQLRowDecodable {
    /// The display name.
    let name: RoomDisplayName
    /// Whether the room is listed in `m.direct`.
    let directness: Directness

    /// Decodes `display_name, directness`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let decoded = StoredRoomName.decode(try row.blob(0)) else {
            throw row.failure(0, .undecodableJSON)
        }
        name = decoded
        directness = try row.code(Directness.self, 1)
    }
}

/// DC's stored encoding of a room's display name (`room_summary.display_name`, DC 10.2): a one-member JSON object
/// whose key names the case, for example `{"heroes":["Alice","Bob"],"others":3}`. DC's decoder is internal to
/// FabricSync, so the ledger reads the documented encoding itself; bytes it cannot read are `corruptRow`.
enum StoredRoomName {
    /// The display name of `bytes`, `nil` when they are not an encoding DC writes.
    static func decode(_ bytes: [UInt8]) -> RoomDisplayName? {
        guard let root = try? JSONDocument.parse(bytes).root, root.kind == .object else {
            return nil
        }
        if let name = try? root.member("named").string() {
            return .named(UserText(name))
        }
        if let alias = try? root.decode(RoomAlias.self, at: "alias") {
            return .alias(alias)
        }
        if let names = strings(root["heroes"]), let others = try? root.member("others").int64(), others >= 0 {
            return .heroes(names.map(UserText.init), others: Int(clamping: others))
        }
        if let former = strings(root["empty"]) {
            return .empty(formerMembers: former.map(UserText.init))
        }
        if let inviter = try? root.member("invitedBy").string() {
            return .invitedBy(UserText(inviter))
        }
        if let room = try? root.decode(RoomId.self, at: "roomId") {
            return .roomId(room)
        }
        return nil
    }

    /// The strings of a JSON array, `nil` when `view` is not an array of strings.
    private static func strings(_ view: JSONView?) -> [String]? {
        guard let elements = try? view?.elements() else {
            return nil
        }
        let strings = elements.compactMap { try? $0.string() }
        return strings.count == elements.count ? strings : nil
    }
}

/// Reads a room summary's name.
enum SummaryNameQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = SummaryNameRow

    /// The SQL.
    var sql: StaticString { "SELECT display_name, directness FROM room_summary WHERE room_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per presented notification.
    var heat: StatementHeat { .hot }
}

/// One state event's stored bytes.
struct StateEventRawRow: Sendable, Equatable, SQLRowDecodable {
    /// The bytes.
    let raw: [UInt8]
    /// Whether DC treats its content as valid.
    let validity: StateContentValidity

    /// Decodes `raw, validity`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        raw = try row.blob(0)
        validity = try row.code(StateContentValidity.self, 1)
    }
}

/// Reads a room's current state event.
enum StateEventRawQuery: StoreQuery {
    /// By room, type and key.
    case byKey

    /// Room, type, key.
    typealias Bindings = Parameters<RoomNid, String, String>
    /// The row.
    typealias Row = StateEventRawRow

    /// The SQL; served by `room_state`'s primary key and `event`'s.
    var sql: StaticString {
        """
        SELECT e.raw, s.validity FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
        WHERE s.room_nid = ?1 AND s.type = ?2 AND s.state_key = ?3
        """
    }
    /// `notify`, reading DC's tables.
    var module: SchemaModuleID { .notify }
    /// Runs per evaluated room.
    var heat: StatementHeat { .hot }
}
