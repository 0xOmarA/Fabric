import FabricStore

/// Inserts one event the way DC's writers store it, unless it is stored; `first_commit` is the pending commit.
enum SummaryTestEvent {
    /// event, room, sender, type, state key, timestamp, bytes, size.
    static let insert: some StoreStatement<
        Parameters<EventNid, RoomNid, UserNid, String, String?, Int64, [UInt8], Int64>
    > = SyncModule.statement(
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?, ?, ?, ?, ?, ?, 1, 1, NULL, ?, ?, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), 2)
        ON CONFLICT (event_nid) DO UPDATE SET timeline_entry = 2 WHERE timeline_entry = 1
        """
    )
}

/// Creates a room's main sequence once; the room's integer doubles as the sequence ID.
enum SummaryTestSequence {
    /// Binds the room.
    static let main: some StoreStatement<RoomNid> = SyncModule.statement(
        "INSERT OR IGNORE INTO timeline_sequence (sequence_id, room_nid, role, membership_epoch, created_commit) VALUES (?1, ?1, 1, 1, 1)"
    )
}

/// Inserts an event item of a main sequence, placed by the pending commit.
enum SummaryTestItem {
    /// sequence, key, event.
    static let event: some StoreStatement<Parameters<RoomNid, [UInt8], EventNid>> = SyncModule.statement(
        """
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        VALUES (?, ?, 1, ?, NULL, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    )
}

/// Records an outgoing item without a relation target.
enum SummaryTestOutgoing {
    /// transaction, room, kind, sealed content, phase.
    static let insert: some StoreStatement<Parameters<String, RoomNid, OutgoingKind, [UInt8], Int64>> = SyncModule.statement(
        """
        INSERT INTO outgoing (txn_id, intent_id, room_nid, lane_seq, kind, target_kind, target_event_nid, target_txn,
                              thread_root_nid, content, phase, progress, failure, event_nid, created_commit)
        VALUES (?1, x'00', ?2, (SELECT count(*) FROM outgoing), ?3, 1, NULL, NULL, NULL, ?4, ?5, NULL,
                CASE WHEN ?5 IN (6, 7) THEN 'failed' END, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    )
}

/// Writes room account data.
enum SummaryTestAccountData {
    /// The upsert, stamped with the pending commit as DC's room account-data writer stamps it.
    /// room, type, content.
    static let upsert: some StoreStatement<Parameters<RoomNid, String, [UInt8]>> = SyncModule.statement(
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (2, ?, ?, ?, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content, updated_commit = excluded.updated_commit
        """
    )
}

/// Writes one valid `m.direct` entry.
enum SummaryTestDirect {
    /// user key, room key.
    static let insert: some StoreStatement<Parameters<String, String>> = SyncModule.statement(
        "INSERT OR REPLACE INTO direct_entry (user_key, room_key, validity) VALUES (?, ?, 1)"
    )
}

/// Writes the server's hints for a room.
enum SummaryTestHint {
    /// room, heroes, joined, invited.
    static let upsert: some StoreStatement<Parameters<RoomNid, [UInt8], Int64?, Int64?>> = SyncModule.statement(
        """
        INSERT OR REPLACE INTO server_hint (room_nid, heroes, joined_count, invited_count, notification_count, highlight_count,
                                            updated_commit)
        VALUES (?, ?, ?, ?, NULL, NULL, 1)
        """
    )
}

/// Overwrites a state key's event bytes with bytes that are not JSON.
enum SummaryTestDamage {
    /// The damage.
    /// room, type, state key.
    static let stateEvent: some StoreStatement<Parameters<RoomNid, String, String>> = SyncModule.statement(
        """
        UPDATE event SET raw = CAST('not json' AS BLOB), raw_size = 8
        WHERE event_nid = (SELECT event_nid FROM room_state WHERE room_nid = ? AND type = ? AND state_key = ?)
        """
    )
}

/// A write that changes no row, to carry a dirty mark.
enum SummaryTestTouch {
    /// Touches nothing.
    static let meta: some StoreStatement<NoBindings> = SyncModule.statement(
        "UPDATE room_meta SET room_epoch = room_epoch WHERE room_nid = -1"
    )
}
