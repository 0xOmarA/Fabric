internal import FabricStore

// The reads of the relations index (DC 8). Every hot statement is an indexed lookup by one key, so a batch
// costs O(changed rows) (DC 4.1, lint L11); the room-scope reads used by `rebuild` and the audit are ordinary.

/// One stored event with its ID, by integer (hot: per changed event and per relation target).
/// Runs per changed event.
enum RelationEventQuery {
    /// The event.
    /// Binds the event's integer.
    static let byNid: some HotQuery<EventNid, RelationEvent> = SyncModule.hotQuery(
        """
        SELECT e.event_nid, r.event_id, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.redaction,
               e.redacted_by, e.raw, e.first_commit, e.timeline_entry
        FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
        WHERE e.event_nid = ?
        """
    )
}

/// The stored relation row of one relating event (hot).
/// Runs per changed event.
enum StoredRelationQuery {
    /// Binds the relating event.
    static let byRelating: some HotQuery<EventNid, RelationRowValue> = SyncModule.hotQuery(
        """
        SELECT relating_nid, room_nid, target_nid, rel_type, raw_rel_type, sender_nid, key, key_norm, validity,
               validity_reason, order_ts
        FROM event_relation WHERE relating_nid = ?
        """
    )
}

/// The events whose outputs depend on one event (hot): relations naming it as their target, and events whose
/// thread assignment waits for it.
/// Runs per changed event.
enum RelationDependentQuery: StoreQuery, SyncStatement, HotStatement {
    /// Relating events whose relation row names the event (`event_relation_target`).
    case relatingTo
    /// Events whose thread assignment waits for the event (`event_thread_waits`).
    case waitingOn

    /// The event depended on.
    typealias Bindings = EventNid
    /// A dependent event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .relatingTo: "SELECT relating_nid FROM event_relation WHERE target_nid = ?"
        case .waitingOn: "SELECT event_nid FROM event_thread WHERE waits_on = ?"
        }
    }
}

/// The valid annotations of one target with the commit that stored each (hot: per touched target), read only
/// from the target's home (`EventHomeQuery`): a valid annotation always lies there (`RelationFormulas` marks one
/// from another room `crossRoom`), so a row of another room that still says valid is stale until that room's
/// rows are recomputed, and the whole-room rebuild (`RelationsRoomModel.computed`, which groups the home's own
/// rows) never counts it either.
/// Runs per touched target.
enum AnnotationInputQuery {
    /// The annotations.
    /// Binds the target and its home.
    static let ofTarget: some HotQuery<Parameters<EventNid, RoomNid>, AnnotationInput> = SyncModule.hotQuery(
        """
        SELECT r.relating_nid, r.sender_nid, r.key, r.key_norm, e.first_commit
        FROM event_relation AS r JOIN event AS e ON e.event_nid = r.relating_nid
        WHERE r.target_nid = ?1 AND r.rel_type = 2 AND r.validity = 1 AND r.room_nid = ?2
        """
    )
}

/// The valid replacements of one original with their selection keys (hot), read only from the original's own
/// room: a valid replacement always lies there (`RelationFormulas` marks one from another room `crossRoom`), so
/// a row of another room that still says valid is stale until that room's rows are recomputed, and the whole-room
/// rebuild (`RelationsRoomModel.computed`, which groups the room's own rows) never counts it either.
/// Runs per touched original.
enum ReplacementInputQuery {
    /// The replacements.
    /// Binds the original and its room.
    static let ofTarget: some HotQuery<Parameters<EventNid, RoomNid>, ReplacementInput> = SyncModule.hotQuery(
        """
        SELECT r.relating_nid, r.order_ts, f.event_id
        FROM event_relation AS r JOIN event_ref AS f ON f.event_nid = r.relating_nid
        WHERE r.target_nid = ?1 AND r.rel_type = 1 AND r.validity = 1 AND r.room_nid = ?2
        """
    )
}

/// The valid replies of one thread root (hot), read only from the root's home (`EventHomeQuery`): a valid reply
/// always lies there (`RelationFormulas` marks one from another room `crossRoom`), so a row of another room that
/// still says valid is stale until that room's rows are recomputed, and the whole-room rebuild
/// (`RelationsRoomModel.computed`, which groups the home's own rows) never counts it either.
/// Runs per touched root.
enum ThreadReplyInputQuery {
    /// The replies.
    /// Binds the root and its home.
    static let ofRoot: some HotQuery<Parameters<EventNid, RoomNid>, ThreadReplyRow> = SyncModule.hotQuery(
        """
        SELECT r.relating_nid, r.room_nid, r.sender_nid, e.first_commit
        FROM event_relation AS r JOIN event AS e ON e.event_nid = r.relating_nid
        WHERE r.target_nid = ?1 AND r.rel_type = 3 AND r.validity = 1 AND r.room_nid = ?2
        """
    )
}

/// An event's slot in its room's main sequence, when it has one (hot: per thread reply of a touched root).
/// Runs per reply.
enum MainPositionQuery {
    /// The order key.
    /// Binds the event.
    /// The `OrderKey` bytes.
    static let ofEvent: some HotQuery<EventNid, [UInt8]> = SyncModule.hotQuery(
        """
        SELECT i.order_key FROM timeline_item AS i JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
        WHERE i.event_nid = ? AND s.role = 1
        """
    )
}

/// The thread an event holds a slot in (`thread_item_event`; hot).
/// Runs per redacted event.
enum ThreadSlotQuery {
    /// The root of the event's thread item.
    /// Binds the event.
    static let rootOf: some HotQuery<EventNid, EventNid> = SyncModule.hotQuery("SELECT root_nid FROM thread_item WHERE event_nid = ?")
}

/// Outgoing reactions and edits whose target is a stored event (DC 8.1 provisional contributions).
///
/// `outgoing` holds only items not yet reconciled, so both reads stay small; the target read has no index
/// and scans that small table.
/// Runs per touched target.
enum OutgoingRelationQuery: StoreQuery, SyncStatement, HotStatement {
    /// The items of one room (`outgoing_room`).
    case ofRoom
    /// The items naming one target.
    case ofTarget

    /// The room or the target integer.
    typealias Bindings = Int64
    /// One item.
    typealias Row = OutgoingRelationRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ofRoom:
            """
            SELECT txn_id, room_nid, kind, target_event_nid, content, lane_seq, created_commit FROM outgoing
            WHERE room_nid = ? AND target_kind = 2 AND kind IN (3, 4) ORDER BY lane_seq
            """
        case .ofTarget:
            """
            SELECT txn_id, room_nid, kind, target_event_nid, content, lane_seq, created_commit FROM outgoing
            WHERE target_event_nid = ? AND target_kind = 2 AND kind IN (3, 4) ORDER BY lane_seq
            """
        }
    }
}

/// Main-timeline events for which four separate relation reads would all return
/// defaults. Drive the primary-key probes from the supplied page, even in a room
/// whose ignored senders leave widely separated rows in that page.
enum PlainMainEventsQuery {
    /// A JSON array of event integers and the main assignment code.
    static let page: some HotQuery<Parameters<String, ThreadAssignmentKind>, EventNid> = SyncModule.hotQuery(
        """
        SELECT a.event_nid
        FROM json_each(?1) AS wanted
        CROSS JOIN event_thread AS a ON a.event_nid = wanted.value
        CROSS JOIN event_effective AS e ON e.event_nid = a.event_nid
        WHERE a.thread = ?2 AND a.root_nid IS NULL AND a.waits_on IS NULL
          AND e.edit_nid IS NULL AND e.pending_edit_txn IS NULL
          AND NOT EXISTS (SELECT 1 FROM reaction_aggregate AS r WHERE r.target_nid = a.event_nid)
          AND NOT EXISTS (SELECT 1 FROM thread_summary AS s WHERE s.root_nid = a.event_nid)
        """
    )
}

/// The stored thread assignment of one event (hot).
/// Runs per changed event.
enum StoredAssignmentQuery {
    /// Binds the event.
    /// The assignment with its event.
    static let ofEvent: some HotQuery<EventNid, StoredAssignment> = SyncModule.hotQuery(
        "SELECT event_nid, thread, root_nid, waits_on FROM event_thread WHERE event_nid = ?"
    )
}

/// The stored effective content pointer of one event (hot).
/// Runs per changed event.
enum StoredEffectiveQuery {
    /// Binds the event.
    /// The pointer with its event.
    static let ofEvent: some HotQuery<EventNid, EffectiveContentValue> = SyncModule.hotQuery(
        "SELECT event_nid, edit_nid, pending_edit_txn, edit_count, content_version FROM event_effective WHERE event_nid = ?"
    )
}

/// The stored reaction aggregates of one target (hot).
/// Runs per touched target.
enum StoredAggregateQuery {
    /// The rows, by grouping key.
    /// Binds the target.
    static let ofTarget: some HotQuery<EventNid, ReactionAggregateValue> = SyncModule.hotQuery(
        """
        SELECT target_nid, key_norm, count, own_relating_nid, own_txn, first_order FROM reaction_aggregate
        WHERE target_nid = ? ORDER BY key_norm
        """
    )
}

/// The rooms the stored aggregates of one target are stored under: its home when they were written (hot).
/// Runs per touched target.
enum StoredAggregateHomeQuery {
    /// Binds the target.
    static let ofTarget: some HotQuery<EventNid, RoomNid> = SyncModule.hotQuery(
        "SELECT DISTINCT room_nid FROM reaction_aggregate WHERE target_nid = ? ORDER BY room_nid"
    )
}

/// The stored summary of one thread (hot).
/// Runs per touched root.
enum StoredSummaryQuery {
    /// Binds the root.
    static let ofRoot: some HotQuery<EventNid, ThreadSummaryValue> = SyncModule.hotQuery(
        """
        SELECT root_nid, room_nid, reply_count, server_count, latest_nid, participated, activity_commit
        FROM thread_summary WHERE root_nid = ?
        """
    )
}
