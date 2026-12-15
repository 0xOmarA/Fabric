import FabricCore
import FabricStore

/// Inserts one event the way DC's timeline writers store it.
enum EventInsert: StoreStatement {
    /// The insert.
    case ifAbsent
    /// event, room, sender, type, timestamp, decode, bytes, size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, Int64, Int64, [UInt8], Int64>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?, ?, ?, ?, NULL, ?, ?, 1, NULL, ?, ?, 1, 1, 2)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes an unedited event's `event_effective` row as the relations index would.
enum EffectiveVersionWrite: StoreStatement {
    /// The upsert.
    case version
    /// event, version.
    typealias Bindings = Parameters<EventNid, [UInt8]>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_effective (event_nid, edit_nid, pending_edit_txn, edit_count, content_version) VALUES (?1, NULL, NULL, 0, ?2)
        ON CONFLICT (event_nid) DO UPDATE SET content_version = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes an edited event's `event_effective` row as the relations index would.
enum EffectiveEditWrite: StoreStatement {
    /// The upsert.
    case edit
    /// event, edit, version.
    typealias Bindings = Parameters<EventNid, EventNid, [UInt8]>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_effective (event_nid, edit_nid, pending_edit_txn, edit_count, content_version) VALUES (?1, ?2, NULL, 1, ?3)
        ON CONFLICT (event_nid) DO UPDATE SET edit_nid = ?2, edit_count = 1, content_version = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Stores an event's redacted form.
enum EventRedaction: StoreStatement {
    /// The update.
    case apply
    /// event, redacted bytes, size, redaction event.
    typealias Bindings = Parameters<EventNid, [UInt8], Int64, EventNid>
    /// The SQL.
    var sql: StaticString {
        "UPDATE event SET raw = ?2, raw_size = ?3, redaction = 2, redacted_by = ?4 WHERE event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes an event's rows as eviction does.
enum EventEviction: StoreStatement {
    /// The event row.
    case event
    /// The effective content pointer.
    case effective
    /// The event.
    typealias Bindings = EventNid
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .event: "DELETE FROM event WHERE event_nid = ?"
        case .effective: "DELETE FROM event_effective WHERE event_nid = ?"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a room's main sequence and its first item.
enum TimelineWrite: StoreStatement {
    /// Removes the room's timeline items.
    case clearItems
    /// Removes the gap records left behind by those items.
    case clearGaps
    /// Creates the main sequence.
    case mainSequence
    /// Creates one gap row.
    case gap
    /// Puts the gap first.
    case gapItem

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .clearItems:
            "DELETE FROM timeline_item WHERE sequence_id IN (SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?)"
        case .clearGaps:
            "DELETE FROM timeline_gap WHERE sequence_id IN (SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?)"
        case .mainSequence:
            "INSERT OR IGNORE INTO timeline_sequence (sequence_id, room_nid, role, membership_epoch, created_commit) VALUES (?1, ?1, 1, 1, 1)"
        case .gap:
            """
            INSERT OR REPLACE INTO timeline_gap (gap_id, sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure, created_commit)
            VALUES (?1, ?1, 'token', NULL, 7, 1, 0, NULL, 1)
            """
        case .gapItem:
            "INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit) VALUES (?1, x'00', 2, NULL, ?1, NULL, 1)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts a boundary item first in a room's main sequence.
enum BoundaryItemWrite: StoreStatement {
    /// The insert.
    case insert
    /// room, boundary code.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The SQL.
    var sql: StaticString {
        "INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit) VALUES (?1, x'00', 3, NULL, NULL, ?2, 1)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a room's meta row with the account's membership.
enum RoomMetaWrite: StoreStatement {
    /// The upsert.
    case meta
    /// room, membership code.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
          state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit, member_partial_reason, bootstrap,
          last_stream_commit, live_gap_seq)
        VALUES (?1, ?2, 1, 1, 1, NULL, 2, NULL, 1, 2, 1, NULL, 1, 1, 0)
        ON CONFLICT (room_nid) DO UPDATE SET own_membership = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes one member row.
enum RoomMemberWrite: StoreStatement {
    /// The upsert.
    case member
    /// room, user, user ID, membership code, display name.
    typealias Bindings = Parameters<RoomNid, UserNid, String, Int64, String?>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_member (room_nid, user_nid, user_id, membership, display_name, avatar_mxc, name_fold)
        VALUES (?1, ?2, ?3, ?4, ?5, NULL, NULL)
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET membership = ?4, display_name = ?5
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the joined-plus-invited count of a room.
enum RoomCountWrite: StoreStatement {
    /// The upsert.
    case count
    /// The room.
    typealias Bindings = RoomNid
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_member_count (room_nid, present)
        VALUES (?1, (SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership IN (1, 2)))
        ON CONFLICT (room_nid) DO UPDATE SET present = excluded.present
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts a state event's row (not timeline-entered).
enum StateEventWrite: StoreStatement {
    /// The insert.
    case event
    /// event, room, sender, type, state key, bytes, size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, String, [UInt8], Int64>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, ?5, 1, 1, 1, NULL, ?6, ?7, 1, 1, 1)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Points current state at an event, written in this commit.
enum CurrentStateWrite: StoreStatement {
    /// The upsert.
    case current
    /// room, type, state key, event.
    typealias Bindings = Parameters<RoomNid, String, String, EventNid>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_state (room_nid, type, state_key, event_nid, validity, source, written_commit)
        VALUES (?1, ?2, ?3, ?4, 1, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid, type, state_key) DO UPDATE SET event_nid = ?4,
          written_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the items of a room's main sequence one by one, each at an order key the caller gives (`SearchStore.setMain`).
enum MainItemWrite: StoreStatement {
    /// An event item: sequence (the room's integer), order key, event.
    case event
    /// A gap item: sequence, order key, gap ID.
    case gapItem
    /// A boundary item: sequence, order key, boundary code (1 room start, 2 visibility limit).
    case boundary

    /// sequence, order key, the item's integer.
    typealias Bindings = Parameters<RoomNid, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .event:
            "INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit) VALUES (?1, ?2, 1, ?3, NULL, NULL, 1)"
        case .gapItem:
            "INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit) VALUES (?1, ?2, 2, NULL, ?3, NULL, 1)"
        case .boundary:
            "INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit) VALUES (?1, ?2, 3, NULL, NULL, ?3, 1)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes one gap row of a room's main sequence.
enum MainGapWrite: StoreStatement {
    /// The insert (a repeated `setMain` replaces the row): gap ID, sequence (the room's integer).
    case insert

    /// gap ID, sequence.
    typealias Bindings = Parameters<Int64, RoomNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO timeline_gap (gap_id, sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure, created_commit)
        VALUES (?1, ?2, 'token', NULL, 7, 1, 0, NULL, 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the facts of a room's summary the directory resolver reads: its kind and whether it is direct.
enum RoomShapeWrite: StoreStatement {
    /// The upsert.
    case shape
    /// room, `RoomKind` code, `Directness` code.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>
    /// The SQL; the other columns take placeholder values no resolver reads.
    var sql: StaticString {
        """
        INSERT INTO room_summary (room_nid, display_name, name_source, kind, directness, encryption, latest_kind, preview_state,
          bump_commit, bump_ts, send_queue, tags, health)
        VALUES (?1, x'00', 1, ?2, ?3, 1, 1, 1, 1, 0, 1, x'', 1)
        ON CONFLICT (room_nid) DO UPDATE SET kind = ?2, directness = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes one row of a space's closure.
enum SpaceClosureWrite: StoreStatement {
    /// The insert.
    case row
    /// space, room, depth.
    typealias Bindings = Parameters<RoomNid, RoomNid, Int64>
    /// The SQL.
    var sql: StaticString { "INSERT INTO space_closure (space_nid, room_nid, depth) VALUES (?, ?, ?)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Sets how an event arrived (`event.first_arrival`: 1 live sync, 3 the sign-in snapshot, 4 a page).
enum EventArrivalWrite: StoreStatement {
    /// The update: event, code.
    case set

    /// event, code.
    typealias Bindings = Parameters<EventNid, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE event SET first_arrival = ?2 WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
