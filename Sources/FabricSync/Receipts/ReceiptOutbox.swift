internal import FabricCore
internal import FabricStore

/// The desired own receipts and read markers, one row per (room, kind, thread) (`receipt_outbox`, DC 11.5).
///
/// The outbox is the coalescing point between commands and the `sync.publishMarker` intent: a command moves
/// the desired position forward only (never backwards), the intent freezes whatever is desired when it
/// prepares, and after the server acknowledged it compares the desired position with what it sent, so one
/// pending intent per key always ends at the newest position. Outbox rows are bookkeeping: no projection
/// reads them (the counts read the local echo in `receipt`).
enum ReceiptOutbox {
    /// Moves the desired position of a key forward to `event` at `key`; an older or equal position changes
    /// nothing.
    static func desire(_ target: OutboxKey, event: EventNid, at key: OrderKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            OutboxUpsert.desire,
            Parameters(target.room, target.kind, target.scope.code, target.scope.rootValue, event, key.bytes), effect: .bookkeeping)
    }

    /// The desired and acknowledged positions of a key, when the key has a row.
    static func row(_ target: OutboxKey, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OutboxRow? {
        try txn.query(OutboxQuery.byKey, Parameters(target.room, target.kind, target.scope.code, target.scope.rootValue)).first
    }

    /// Records that the server acknowledged the position at `key`.
    static func acknowledge(_ target: OutboxKey, sent key: OrderKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            OutboxSent.acknowledge,
            Parameters(key.bytes, target.room, target.kind, target.scope.code, target.scope.rootValue), effect: .bookkeeping)
    }
}

/// The key of one outbox row.
struct OutboxKey: Sendable, Hashable {
    /// The room.
    let room: RoomNid
    /// The marker kind.
    let kind: OwnMarkerKind
    /// The thread (unthreaded for the fully-read marker).
    let scope: ReceiptScope
}

/// One outbox row.
struct OutboxRow: Sendable, Equatable, SQLRowDecodable {
    /// The desired event.
    let event: EventNid
    /// Its key.
    let desired: OrderKey
    /// The key of the last acknowledged position, when one was acknowledged.
    let sent: OrderKey?

    /// Decodes `event_nid, desired_key, sent_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        desired = try row.orderKey(1)
        sent = try ReceiptKeys.optionalKey(row, 2)
    }

    /// Whether a newer position than the acknowledged one is desired.
    var pending: OutboxProgress {
        switch sent {
        case .some(let sent) where sent >= desired: .upToDate
        case .some, .none: .newerDesired
        }
    }
}

/// Whether an outbox row still has something to send.
enum OutboxProgress: Sendable, Equatable {
    /// The acknowledged position is the desired one.
    case upToDate
    /// A newer position is desired.
    case newerDesired
}

/// Moves a desired position forward.
enum OutboxUpsert: StoreStatement {
    /// Insert, or replace when the new key is greater.
    case desire

    /// Room, kind, thread code, root placeholder or root, event, key.
    typealias Bindings = Parameters<RoomNid, OwnMarkerKind, ReceiptThread, Int64, EventNid, [UInt8]>

    /// The SQL; the `WHERE` of the update keeps the outbox from moving backwards.
    var sql: StaticString {
        """
        INSERT INTO receipt_outbox (room_nid, kind, thread, thread_root_nid, event_nid, desired_key, sent_key)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, NULL)
        ON CONFLICT (room_nid, kind, thread, thread_root_nid) DO UPDATE SET
          event_nid = excluded.event_nid, desired_key = excluded.desired_key
        WHERE excluded.desired_key > receipt_outbox.desired_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per marker command.
    var heat: StatementHeat { .hot }
}

/// Reads one outbox row.
enum OutboxQuery: StoreQuery {
    /// By key.
    case byKey

    /// Room, kind, thread code, root placeholder or root.
    typealias Bindings = Parameters<RoomNid, OwnMarkerKind, ReceiptThread, Int64>
    /// The row.
    typealias Row = OutboxRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT event_nid, desired_key, sent_key FROM receipt_outbox
        WHERE room_nid = ?1 AND kind = ?2 AND thread = ?3 AND thread_root_nid = ?4
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per intent step.
    var heat: StatementHeat { .hot }
}

/// Records an acknowledged position.
enum OutboxSent: StoreStatement {
    /// Raise `sent_key`.
    case acknowledge

    /// Key, then room, kind, thread code, root placeholder or root.
    typealias Bindings = Parameters<[UInt8], RoomNid, OwnMarkerKind, ReceiptThread, Int64>

    /// The SQL; an acknowledgement of an older position (a late retry) never lowers it.
    var sql: StaticString {
        """
        UPDATE receipt_outbox SET sent_key = ?1
        WHERE room_nid = ?2 AND kind = ?3 AND thread = ?4 AND thread_root_nid = ?5 AND (sent_key IS NULL OR sent_key < ?1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per acknowledged request.
    var heat: StatementHeat { .hot }
}
