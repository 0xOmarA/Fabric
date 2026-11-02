package import FabricCore
package import FabricStore

/// The third source of DC's own-join classification (DC 9.1 "Own join classification", PN 5.1 `OwnJoinKind`): the
/// user's nearest earlier own member event in the same timeline sequence, when no gap lies between the two.
///
/// `unsigned.prev_content` and `unsigned.replaces_state` are bookkeeping a server may leave out (the sweep's
/// `spec-minimum` profile does), and then an own join could not be classified at all: PN's horizon was never raised
/// to the join, so the pre-join history a join's batch carries became notification candidates (PN-S52, W13.1's
/// fault-matrix sweep). Items adjacent in a sequence with no gap item between them are contiguous in server order (DC
/// 7.3: no window presents events across a gap as contiguous), so the own member event right before the join in that
/// run is the state the join replaced: its membership is the previous own membership. A join's batch carries the own
/// invite before the join whenever it reaches back that far, which is what classifies the join of an invite accepted
/// here or on another device.
///
/// ```swift
/// if case .found(let previous) = try AdjacentOwnMember.before(join, account: me, in: txn) { … }
/// ```
package enum AdjacentOwnMember {
    /// The own member event placed right before `event` in its sequence with no gap between, or `.unknown`.
    package static func before<Store: RelationsReading & ~Copyable>(
        _ event: EventNid, room: RoomNid, account: UserId, in store: borrowing Store
    ) throws(StoreFailure) -> AdjacentOwnMemberLookup {
        guard let slot = try store.query(UnreadEventSlotQuery.ofEvent, event).first,
            let previous = try store.query(EarlierOwnMemberQuery.nearest, Parameters(room, account.rawValue, slot.sequence, slot.key)).first
        else {
            return .unknown
        }
        let gapBetween = try store.query(GapBetweenQuery.exists, Parameters(slot.sequence, previous.key, slot.key)).first ?? 1
        guard gapBetween == 0 else {
            return .unknown
        }
        return .found(event: previous.event, raw: previous.raw)
    }

    /// The own member event placed right after `event` in its sequence with no gap between, or `.unknown`: the event
    /// whose previous own membership `event` now states, when a gap-fill page places `event` before an own join an
    /// earlier page placed (PN 1.7.3, the join's late classification).
    package static func after<Store: RelationsReading & ~Copyable>(
        _ event: EventNid, room: RoomNid, account: UserId, in store: borrowing Store
    ) throws(StoreFailure) -> AdjacentOwnMemberLookup {
        guard let slot = try store.query(UnreadEventSlotQuery.ofEvent, event).first,
            let next = try store.query(LaterOwnMemberQuery.nearest, Parameters(room, account.rawValue, slot.sequence, slot.key)).first
        else {
            return .unknown
        }
        let gapBetween = try store.query(GapBetweenQuery.exists, Parameters(slot.sequence, slot.key, next.key)).first ?? 1
        guard gapBetween == 0 else {
            return .unknown
        }
        return .found(event: next.event, raw: next.raw)
    }
}

/// The fourth source of DC's own-join classification (DC 9.1, BB CR-W13-4): the user's own member event that the
/// batch placing a join stored without placing it before the join, which is the legacy `state` block's: that block is
/// the state at the start of the batch's timeline (spec `/sync`, without `use_state_after`), so its own member event is
/// the state the batch's first own member event replaced. A batch that stores one holds a contiguous timeline from that
/// point on, so the join it is asked about has no own member event before it in the batch (`AdjacentOwnMember.before`
/// would have answered); an own member event the batch placed after the join is never read as its previous. A
/// `state_after` block holds the state at the timeline's end, whose own member event the timeline holds itself, so such a
/// batch stores none. This classifies the join of an invite accepted long before the batch's first event (PN-S47) on a
/// server that sends neither unsigned field.
///
/// ```swift
/// if case .found(_, let raw) = try BatchStartOwnMember.of(join, room: room, account: me, in: txn) { … }
/// ```
package enum BatchStartOwnMember {
    /// The own member event stored with `join` by its batch and not placed after it, when exactly one is.
    package static func of<Store: RelationsReading & ~Copyable>(
        _ join: EventNid, room: RoomNid, account: UserId, in store: borrowing Store
    ) throws(StoreFailure) -> AdjacentOwnMemberLookup {
        guard let slot = try store.query(UnreadEventSlotQuery.ofEvent, join).first else {
            return .unknown
        }
        let rows = try store.query(BatchStartOwnMemberQuery.stored, Parameters(room, account.rawValue, slot.sequence, join, slot.key))
        guard rows.count == 1, let row = rows.first else {
            return .unknown
        }
        return .found(event: row.event, raw: row.raw)
    }
}

/// What `AdjacentOwnMember.before` found.
package enum AdjacentOwnMemberLookup: Sendable, Equatable {
    /// The previous own member event, contiguous with the event asked about, with its stored bytes.
    case found(event: EventNid, raw: [UInt8])
    /// No own member event precedes it in its sequence, or a gap lies between: the previous membership is unknown.
    case unknown
}

/// The user's newest own member event placed in a sequence before a key.
private enum EarlierOwnMemberQuery: StoreQuery {
    /// Nearest first.
    case nearest

    /// The room, the user's ID as the state key, the sequence and the key.
    typealias Bindings = Parameters<RoomNid, String, SequenceID, OrderKey>
    /// One placed own member event.
    typealias Row = OwnPlacedMemberRow

    /// The SQL; `event_member_key` narrows to the user's own member events and `timeline_item_event` finds each slot.
    /// `CROSS JOIN` keeps the own member events as the outer loop: without it SQLite walks the sequence from the key
    /// to skip the sort, an item at a time, which reads every item between the key and the nearest own member event.
    var sql: StaticString {
        """
        SELECT e.event_nid, ti.order_key, e.raw FROM event AS e
        CROSS JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
        WHERE e.room_nid = ?1 AND e.type = 'm.room.member' AND e.state_key = ?2 AND ti.sequence_id = ?3 AND ti.order_key < ?4
        ORDER BY ti.order_key DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per own join neither unsigned field classifies.
    var heat: StatementHeat { .hot }
}

/// The user's oldest own member event placed in a sequence after a key.
private enum LaterOwnMemberQuery: StoreQuery {
    /// Nearest first.
    case nearest

    /// The room, the user's ID as the state key, the sequence and the key.
    typealias Bindings = Parameters<RoomNid, String, SequenceID, OrderKey>
    /// One placed own member event.
    typealias Row = OwnPlacedMemberRow

    /// The SQL; `event_member_key` narrows to the user's own member events and `timeline_item_event` finds each slot.
    /// `CROSS JOIN` keeps the own member events as the outer loop: without it SQLite walks the sequence from the key
    /// to skip the sort, an item at a time, which reads every item between the key and the nearest own member event.
    var sql: StaticString {
        """
        SELECT e.event_nid, ti.order_key, e.raw FROM event AS e
        CROSS JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
        WHERE e.room_nid = ?1 AND e.type = 'm.room.member' AND e.state_key = ?2 AND ti.sequence_id = ?3 AND ti.order_key > ?4
        ORDER BY ti.order_key LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per own member event a gap-fill page places.
    var heat: StatementHeat { .hot }
}

/// The user's own member events a join's batch stored, other than the join, that no item of the join's sequence holds
/// after the join.
private enum BatchStartOwnMemberQuery: StoreQuery {
    /// The stored events.
    case stored

    /// The room, the user's ID as the state key, the join's sequence, the join and its key.
    typealias Bindings = Parameters<RoomNid, String, SequenceID, EventNid, OrderKey>
    /// One stored own member event.
    typealias Row = StoredOwnMemberRow

    /// The SQL; two rows at most, since only one decides. `event_member_key` narrows to the user's own member events.
    var sql: StaticString {
        """
        SELECT e.event_nid, e.raw FROM event AS e JOIN event AS j ON j.event_nid = ?4
        WHERE e.room_nid = ?1 AND e.type = 'm.room.member' AND e.state_key = ?2 AND e.first_commit = j.first_commit
          AND e.event_nid != ?4
          AND NOT EXISTS (SELECT 1 FROM timeline_item AS ti WHERE ti.event_nid = e.event_nid AND ti.sequence_id = ?3 AND ti.order_key > ?5)
        LIMIT 2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per own join no other source classifies.
    var heat: StatementHeat { .hot }
}

/// One stored own member event and its bytes.
struct StoredOwnMemberRow: Sendable, SQLRowDecodable {
    /// The event.
    let event: EventNid
    /// Its stored bytes.
    let raw: [UInt8]

    /// Decodes `event_nid, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        raw = try row.blob(1)
    }
}

/// Whether a gap item lies strictly between two keys of a sequence.
private enum GapBetweenQuery: StoreQuery {
    /// 1 when one does, else 0.
    case exists

    /// The sequence and the two keys, older first.
    typealias Bindings = Parameters<SequenceID, OrderKey, OrderKey>
    /// 0 or 1.
    typealias Row = Int64

    /// The SQL; `kind` 2 is a gap (`ItemKind.gap`).
    var sql: StaticString {
        """
        SELECT EXISTS (SELECT 1 FROM timeline_item WHERE sequence_id = ?1 AND order_key > ?2 AND order_key < ?3 AND kind = 2)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per own join neither unsigned field classifies.
    var heat: StatementHeat { .hot }
}
