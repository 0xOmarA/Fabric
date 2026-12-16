internal import FabricStore

// The statements of DC 3.4's `receipt` and `fully_read` tables. `resolved_key` only ever rises: every write
// keeps the greater of the stored and the offered key (DC 11.1), so no statement can move a position back.

/// Writes a received or echoed receipt.
/// Per received receipt.
enum ReceiptUpsert {
    /// Insert, or replace the event and raise the resolved key.
    /// Room, user, type code, raw type, thread code, root placeholder or root, event, `ts`, resolved key.
    static let receipt: some HotStatement<
        Parameters<RoomNid, UserNid, ReceiptType, String, ReceiptThread, Int64, EventNid, Int64?, [UInt8]?>
    > = SyncModule.hotStatement(
        """
        INSERT INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts,
                             resolved_key, updated_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid, user_nid, raw_type, thread, thread_root_nid) DO UPDATE SET
          event_nid = excluded.event_nid, receipt_ts = excluded.receipt_ts,
          resolved_key = CASE
            WHEN excluded.resolved_key IS NOT NULL AND (receipt.resolved_key IS NULL OR excluded.resolved_key > receipt.resolved_key)
            THEN excluded.resolved_key ELSE receipt.resolved_key END,
          updated_commit = excluded.updated_commit
        """
    )
}

/// Reads one receipt row by key.
/// Per own receipt.
enum ReceiptRowQuery {
    /// Room, user, raw type, thread code, root placeholder or root.
    static let byKey: some HotQuery<Parameters<RoomNid, UserNid, String, ReceiptThread, Int64>, ReceiptPositionRow> = SyncModule.hotQuery(
        """
        SELECT event_nid, resolved_key FROM receipt
        WHERE room_nid = ?1 AND user_nid = ?2 AND raw_type = ?3 AND thread = ?4 AND thread_root_nid = ?5
        """
    )
}

/// Reads one user's receipt rows of a room with the event each names.
/// Per merge.
enum UserReceiptsQuery {
    /// Every row of the user in the room.
    /// Room and user.
    static let ofRoom: some HotQuery<Parameters<RoomNid, UserNid>, UserReceiptRow> = SyncModule.hotQuery(
        """
        SELECT raw_type, thread, thread_root_nid, event_nid, resolved_key FROM receipt WHERE room_nid = ?1 AND user_nid = ?2
        """
    )
}

/// Raises the resolved key of one receipt row.
/// Per own receipt resolved by a merge.
enum ReceiptResolve {
    /// Binds the key, then room, user, raw type, thread code, root placeholder or root.
    /// The `WHERE` keeps the key from falling.
    static let byKey: some HotStatement<Parameters<[UInt8], RoomNid, UserNid, String, ReceiptThread, Int64>> = SyncModule.hotStatement(
        """
        UPDATE receipt SET resolved_key = ?1
        WHERE room_nid = ?2 AND user_nid = ?3 AND raw_type = ?4 AND thread = ?5 AND thread_root_nid = ?6
          AND (resolved_key IS NULL OR resolved_key < ?1)
        """
    )
}

/// Raises the resolved keys of other users' receipts whose events this transaction placed in main.
/// Per merge that placed events in main.
enum OthersReceiptsResolve {
    /// Every user except the account's.
    /// Room, main sequence, the account's user.
    /// One range scan of the room's receipts with an index lookup per row.
    static let exceptUser: some HotStatement<Parameters<RoomNid, SequenceID, UserNid>> = SyncModule.hotStatement(
        """
        UPDATE receipt SET resolved_key = ti.order_key FROM timeline_item AS ti
        WHERE receipt.room_nid = ?1 AND receipt.user_nid <> ?3 AND ti.event_nid = receipt.event_nid AND ti.sequence_id = ?2
          AND ti.inserted_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
          AND (receipt.resolved_key IS NULL OR receipt.resolved_key < ti.order_key)
        """
    )
}

/// Raises the resolved keys of every user's receipts whose events this transaction placed in main, for a
/// store that has not interned the account's user (so no row is the user's own).
/// Per merge that placed events in main.
enum AllReceiptsResolve {
    /// Every user.
    /// Room, main sequence.
    static let everyone: some HotStatement<Parameters<RoomNid, SequenceID>> = SyncModule.hotStatement(
        """
        UPDATE receipt SET resolved_key = ti.order_key FROM timeline_item AS ti
        WHERE receipt.room_nid = ?1 AND ti.event_nid = receipt.event_nid AND ti.sequence_id = ?2
          AND ti.inserted_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
          AND (receipt.resolved_key IS NULL OR receipt.resolved_key < ti.order_key)
        """
    )
}

/// Writes the own `m.fully_read` marker.
/// Per marker.
enum FullyReadUpsert {
    /// Insert, or replace the event and raise the resolved key.
    /// Room, event, resolved key.
    static let marker: some HotStatement<Parameters<RoomNid, EventNid, [UInt8]?>> = SyncModule.hotStatement(
        """
        INSERT INTO fully_read (room_nid, event_nid, resolved_key) VALUES (?1, ?2, ?3)
        ON CONFLICT (room_nid) DO UPDATE SET
          event_nid = excluded.event_nid,
          resolved_key = CASE
            WHEN excluded.resolved_key IS NOT NULL AND (fully_read.resolved_key IS NULL OR excluded.resolved_key > fully_read.resolved_key)
            THEN excluded.resolved_key ELSE fully_read.resolved_key END
        """
    )
}

/// Reads the own `m.fully_read` marker of a room.
/// Per marker and per merge.
enum FullyReadQuery {
    /// Binds the room.
    static let ofRoom: some HotQuery<RoomNid, ReceiptPositionRow> = SyncModule.hotQuery(
        "SELECT event_nid, resolved_key FROM fully_read WHERE room_nid = ?1"
    )
}

/// Raises the resolved key of the own `m.fully_read` marker.
/// Per merge that placed the marker's event.
enum FullyReadResolve {
    /// Binds the key and the room.
    /// The `WHERE` keeps the key from falling.
    static let ofRoom: some HotStatement<Parameters<[UInt8], RoomNid>> = SyncModule.hotStatement(
        "UPDATE fully_read SET resolved_key = ?1 WHERE room_nid = ?2 AND (resolved_key IS NULL OR resolved_key < ?1)"
    )
}

/// The event and resolved key of a receipt or marker row.
struct ReceiptPositionRow: Sendable, Equatable, SQLRowDecodable {
    /// The event the latest receipt names.
    let event: EventNid
    /// The greatest placed key any receipt of the key named.
    let resolved: OrderKey?

    /// Decodes `event_nid, resolved_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        resolved = try ReceiptKeys.optionalKey(row, 1)
    }
}

/// One receipt row of a user.
struct UserReceiptRow: Sendable, SQLRowDecodable {
    /// The raw type.
    let rawType: String
    /// The thread.
    let scope: ReceiptScope
    /// The event named.
    let event: EventNid
    /// The resolved key.
    let resolved: OrderKey?

    /// Decodes `raw_type, thread, thread_root_nid, event_nid, resolved_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        rawType = try row.text(0)
        scope = try ReceiptScope(code: try row.code(ReceiptThread.self, 1), root: try row.int64(2), row: row)
        event = try row.eventNid(3)
        resolved = try ReceiptKeys.optionalKey(row, 4)
    }
}

/// Order keys in receipt columns.
enum ReceiptKeys {
    /// The optional key at `index`; malformed bytes are `corruptRow(.outOfRange)`.
    static func optionalKey(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> OrderKey? {
        guard let bytes = try row.optionalBlob(index) else {
            return nil
        }
        do {
            return try OrderKey(bytes: bytes)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }
}
