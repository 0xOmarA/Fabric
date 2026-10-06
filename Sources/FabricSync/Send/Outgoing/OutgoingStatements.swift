internal import FabricCore
internal import FabricStore
internal import FabricWork

// The statements of the send pipeline over `outgoing` (DC 3.4): every read and write goes through the primary
// key (`txn_id`) or the `outgoing_room` index; the pending-target update scans the small table of unreconciled
// items, which holds only what is still in flight.

/// Inserts an outgoing row; a row with the same transaction ID is kept.
enum OutgoingInsert: StoreStatement {
    /// The insert.
    case insert

    /// The ten columns of `OutgoingInsertBindings`.
    typealias Bindings = OutgoingInsertBindings

    /// The SQL: a new item is `queued` (code 1).
    var sql: StaticString {
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn,
                              thread_root_nid, content, phase, progress, failure, event_nid, created_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 1, NULL, NULL, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (txn_id) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per imported send.
    var heat: StatementHeat { .hot }
}

/// Reads one row by transaction ID.
enum OutgoingRecordQuery: StoreQuery {
    /// By transaction ID.
    case byTransaction

    /// The transaction ID text.
    typealias Bindings = String
    /// The row.
    typealias Row = OutgoingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
               content, phase, progress, failure, event_nid, created_commit
        FROM outgoing WHERE txn_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per step of a send.
    var heat: StatementHeat { .hot }
}

/// Reads the rows of one room in queue order (`outgoing_room`).
enum OutgoingRoomQuery: StoreQuery {
    /// One room's items.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = OutgoingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
               content, phase, progress, failure, event_nid, created_commit
        FROM outgoing WHERE room_nid = ?1 ORDER BY lane_seq
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per timeline frame of a room with pending items.
    var heat: StatementHeat { .hot }
}

/// Reads every row; the "not sent" list scans the small table of unreconciled items.
enum OutgoingAllQuery: StoreQuery {
    /// Every item.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = OutgoingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
               content, phase, progress, failure, event_nid, created_commit
        FROM outgoing ORDER BY room_nid, lane_seq
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads the rows that relate to one pending item; the small table of unreconciled items is scanned.
enum OutgoingDependentsQuery: StoreQuery {
    /// By the pending item's transaction ID.
    case ofPending

    /// The pending transaction ID.
    typealias Bindings = String
    /// One row.
    typealias Row = OutgoingRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn, thread_root_nid,
               content, phase, progress, failure, event_nid, created_commit
        FROM outgoing WHERE target_kind = 3 AND target_txn = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a row's phase columns.
enum OutgoingPhaseUpdate: StoreStatement {
    /// By transaction ID.
    case byTransaction

    /// Phase, progress, detail, event, transaction ID.
    typealias Bindings = Parameters<OutgoingPhaseCode, Int64?, String?, EventNid?, String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE outgoing SET phase = ?1, progress = ?2, failure = ?3, event_nid = ?4 WHERE txn_id = ?5"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per step of a send.
    var heat: StatementHeat { .hot }
}

/// Rewrites a row's sealed content.
enum OutgoingContentUpdate: StoreStatement {
    /// By transaction ID.
    case byTransaction

    /// Sealed content and transaction ID.
    typealias Bindings = Parameters<SealedBlob, String>

    /// The SQL.
    var sql: StaticString { "UPDATE outgoing SET content = ?1 WHERE txn_id = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes a row.
enum OutgoingDelete: StoreStatement {
    /// By transaction ID.
    case byTransaction

    /// The transaction ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM outgoing WHERE txn_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per reconciled event.
    var heat: StatementHeat { .hot }
}

/// Points rows that relate to a pending item at the event it became.
enum OutgoingTargetResolve: StoreStatement {
    /// The update.
    case pending

    /// The event's integer and the pending transaction ID.
    typealias Bindings = Parameters<EventNid, String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE outgoing SET target_kind = 2, target_event_nid = ?1, target_txn = NULL WHERE target_kind = 3 AND target_txn = ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Finds the item a placed event reconciles (DC 12.6): by the server's event ID first, then by `unsigned.transaction_id`.
enum OutgoingMatchQuery: StoreQuery {
    /// By the event a `sent` row recorded.
    case byEvent

    /// The event's integer.
    typealias Bindings = EventNid
    /// The transaction ID.
    typealias Row = String

    /// The SQL: rows of the small unreconciled table.
    var sql: StaticString { "SELECT txn_id FROM outgoing WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the link from an own transaction ID to its event (DC 3.3 `event_txn`).
enum EventTransactionInsert: StoreStatement {
    /// The upsert.
    case link

    /// Transaction ID, event, intent (present iff the intent still exists).
    typealias Bindings = Parameters<String, EventNid, [UInt8]?>

    /// The SQL: a link written again only refreshes whether its intent still exists.
    var sql: StaticString {
        """
        INSERT INTO event_txn (txn_id, event_nid, intent_id) VALUES (?1, ?2, ?3)
        ON CONFLICT (txn_id) DO UPDATE SET intent_id = excluded.intent_id
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per reconciled event.
    var heat: StatementHeat { .hot }
}

/// One `outgoing` row as stored, its integers not yet resolved to identifiers.
struct OutgoingRow: Sendable, SQLRowDecodable {
    /// `txn_id`.
    let transaction: TransactionId
    /// `intent_id`.
    let intent: IntentID
    /// `room_nid`.
    let room: RoomNid
    /// `lane_seq`.
    let laneSequence: Int64
    /// `kind`.
    let kind: OutgoingKind
    /// `target_kind`.
    let targetKind: RelationTargetKind
    /// `target_event_nid`.
    let targetEvent: EventNid?
    /// `target_txn`.
    let targetPending: TransactionId?
    /// `thread_root_nid`.
    let thread: EventNid?
    /// `content`.
    let content: SealedBlob
    /// The phase columns, the event still an integer.
    let phase: OutgoingPhaseCode
    /// `progress`.
    let progress: Int64?
    /// `failure`.
    let detail: String?
    /// `event_nid`.
    let event: EventNid?
    /// `created_commit`.
    let createdCommit: Int64

    /// Decodes the fifteen columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        transaction = try Self.transaction(row, 0)
        do {
            intent = try IntentID(bytes: try row.blob(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        room = try Self.nid(row, 2)
        laneSequence = try row.int64(3)
        kind = try row.code(OutgoingKind.self, 4)
        targetKind = try row.code(RelationTargetKind.self, 5)
        targetEvent = try row.optionalInt64(6).map { value throws(StoreFailure) in try Self.nid(value, row, 6) }
        targetPending = try row.optionalText(7).map { text throws(StoreFailure) in try Self.transaction(text, row, 7) }
        thread = try row.optionalInt64(8).map { value throws(StoreFailure) in try Self.nid(value, row, 8) }
        content = SealedBlob(bytes: try row.blob(9))
        phase = try row.code(OutgoingPhaseCode.self, 10)
        progress = try row.optionalInt64(11)
        detail = try row.optionalText(12)
        event = try row.optionalInt64(13).map { value throws(StoreFailure) in try Self.nid(value, row, 13) }
        createdCommit = try row.int64(14)
    }

    /// The record, with its room, target, thread and event resolved to identifiers.
    func record<Store: RelationsReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> OutgoingRecord {
        let roomId = try Self.resolve(try store.identifier(of: room), column: "outgoing.room_nid")
        let target: SendTarget =
            switch (targetKind, targetEvent, targetPending) {
            case (.none, _, _): .none
            case (.event, .some(let nid), _): .event(try Self.resolve(try store.identifier(of: nid), column: "outgoing.target_event_nid"))
            case (.pendingTxn, _, .some(let pending)): .pending(pending)
            case (.event, .none, _), (.pendingTxn, _, .none):
                throw .corruptRow(RowLocation(module: .sync, column: "outgoing.target_kind", defect: .missingColumn))
            }
        let threadRoot: SendThread =
            switch thread {
            case .none: .main
            case .some(let nid): .thread(root: try Self.resolve(try store.identifier(of: nid), column: "outgoing.thread_root_nid"))
            }
        let sentEvent: EventId? = try event.map { nid throws(StoreFailure) in
            try Self.resolve(try store.identifier(of: nid), column: "outgoing.event_nid")
        }
        let columns = PhaseColumns(code: phase, progress: progress, detail: detail, event: sentEvent)
        return OutgoingRecord(
            transaction: transaction, intent: intent, room: roomId, roomNid: room, laneSequence: laneSequence, kind: kind, target: target,
            thread: threadRoot, sealedContent: content, phase: try columns.phase(), createdCommit: createdCommit)
    }

    /// An identifier behind a stored integer; a dangling integer is a corrupt row.
    private static func resolve<Value>(_ lookup: InternLookup<Value>, column: String) throws(StoreFailure) -> Value {
        guard case .interned(let value) = lookup else {
            throw .corruptRow(RowLocation(module: .sync, column: column, defect: .outOfRange))
        }
        return value
    }

    /// A transaction ID column.
    private static func transaction(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> TransactionId {
        try transaction(try row.text(index), row, index)
    }

    /// A transaction ID read from text.
    private static func transaction(_ text: String, _ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> TransactionId {
        do {
            return try TransactionId(text)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }

    /// An interned integer column.
    private static func nid<Kind: InternedKind>(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> InternedID<Kind> {
        try nid(try row.int64(index), row, index)
    }

    /// An interned integer read from a value.
    private static func nid<Kind: InternedKind>(_ value: Int64, _ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure)
        -> InternedID<Kind>
    {
        do {
            return try InternedID(value)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }
}
