internal import FabricStore

// The writes of the timeline merge. Every write stamps the commit being built: the writer advances
// `store_meta.commit_seq` once, after the body, so that commit is `commit_seq + 1`.

/// Creates a sequence.
enum SequenceInsert: StoreStatement {
    /// The insert.
    case sequence

    /// Room, role, membership epoch.
    typealias Bindings = Parameters<RoomNid, SequenceRole, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_sequence (room_nid, role, membership_epoch, created_commit)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a merge creates main or an island.
    var heat: StatementHeat { .hot }
}

/// Removes a folded island's sequence row.
enum SequenceDelete: StoreStatement {
    /// By ID.
    case byID

    /// The sequence.
    typealias Bindings = SequenceID

    /// The SQL.
    var sql: StaticString { "DELETE FROM timeline_sequence WHERE sequence_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a merge folds an island.
    var heat: StatementHeat { .hot }
}

/// Inserts an item.
enum ItemInsert: StoreStatement {
    /// The insert.
    case item

    /// The item.
    typealias Bindings = SlotItem

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per placed event.
    var heat: StatementHeat { .hot }
}

/// Removes an item by its key.
enum ItemDelete: StoreStatement {
    /// By sequence and key.
    case byKey

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, OrderKey>

    /// The SQL.
    var sql: StaticString { "DELETE FROM timeline_item WHERE sequence_id = ?1 AND order_key = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per deleted gap and per folded island item.
    var heat: StatementHeat { .hot }
}

/// Inserts a gap row; a new gap is idle with no attempts.
enum GapInsert: StoreStatement {
    /// The insert.
    case gap

    /// Sequence, backward token, forward token, cause.
    typealias Bindings = Parameters<SequenceID, String?, String?, GapCause>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO timeline_gap (sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure,
                                  created_commit)
        VALUES (?1, ?2, ?3, ?4, 1, 0, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per recorded gap.
    var heat: StatementHeat { .hot }
}

/// Rewrites a gap's sequence, tokens, cause and creation commit; its fill state is kept.
enum GapUpdate: StoreStatement {
    /// By ID.
    case byID

    /// Gap, sequence, backward token, forward token, cause, created commit.
    typealias Bindings = Parameters<GapID, SequenceID, String?, String?, GapCause, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE timeline_gap SET sequence_id = ?2, backward_token = ?3, forward_token = ?4, cause = ?5,
                                created_commit = ?6
        WHERE gap_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per gap a merge changes.
    var heat: StatementHeat { .hot }
}

/// Removes a gap row.
enum GapDelete: StoreStatement {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = GapID

    /// The SQL.
    var sql: StaticString { "DELETE FROM timeline_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per closed or coalesced gap.
    var heat: StatementHeat { .hot }
}

/// Writes a room's live columns.
enum LiveUpdate: StoreStatement {
    /// The update.
    case room

    /// Room, live state, live epoch, and the amount `live_gap_seq` moves.
    typealias Bindings = Parameters<RoomNid, LiveState, Int64?, Int64>

    /// The SQL.
    var sql: StaticString {
        "UPDATE room_meta SET live_state = ?2, live_epoch = ?3, live_gap_seq = live_gap_seq + ?4 WHERE room_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per sync merge.
    var heat: StatementHeat { .hot }
}

/// Stores an event the first time a batch carries it; an event already stored (fetched by ID, a relation
/// source, an own event recorded by the send path) keeps its row and its first arrival (DC 7.6). Either way the
/// event has now entered the timeline (`TimelineEntry.entered`), also when only a state block stored it before,
/// which makes it an input of the relations index (DC 8.1).
enum EventRowInsert: StoreStatement {
    /// The insert.
    case ifAbsent

    /// Event, room, sender, type, state key, timestamp, decode, raw bytes, their size, arrival.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, String?, Int64, DecodeOutcome, [UInt8], Int64, Arrival>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction,
                           redacted_by, raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 1, NULL, ?8, ?9, ?10, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), 2)
        ON CONFLICT (event_nid) DO UPDATE SET timeline_entry = 2 WHERE timeline_entry = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per event of a batch.
    var heat: StatementHeat { .hot }
}

/// Items bind as the columns of `ItemInsert`.
extension SlotItem: SQLBindable {
    /// Binds `sequence_id, order_key, kind, event_nid, gap_id, boundary` for `ItemInsert`.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try sequence.bind(to: &cursor)
        try order.bind(to: &cursor)
        switch content {
        case .event(let event):
            try Parameters(ItemKind.event, Optional(event), GapID?.none, TimelineBoundary?.none).bind(to: &cursor)
        case .gap(let gap):
            try Parameters(ItemKind.gap, EventNid?.none, Optional(gap), TimelineBoundary?.none).bind(to: &cursor)
        case .boundary(let boundary):
            try Parameters(ItemKind.boundary, EventNid?.none, GapID?.none, Optional(boundary)).bind(to: &cursor)
        }
    }
}
