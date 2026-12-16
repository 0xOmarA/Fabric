internal import FabricStore

// The writes of the timeline merge. Every write stamps the commit being built: the writer advances
// `store_meta.commit_seq` once, after the body, so that commit is `commit_seq + 1`.

/// Sequence, item, gap and event writes in a timeline merge.
enum TimelineWriteSQL {
    /// Creates a sequence.
    /// Runs when a merge creates main or an island.
    /// Room, role, membership epoch.
    static let insertSequence: some HotStatement<Parameters<RoomNid, SequenceRole, Int64>> = SyncModule.hotStatement(
        """
        INSERT INTO timeline_sequence (room_nid, role, membership_epoch, created_commit)
        VALUES (?1, ?2, ?3, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    )

    /// Removes a folded island's sequence row.
    /// Runs when a merge folds an island.
    /// Binds the sequence.
    static let deleteSequence: some HotStatement<SequenceID> = SyncModule.hotStatement("DELETE FROM timeline_sequence WHERE sequence_id = ?1")

    /// Inserts an item.
    /// Runs per placed event.
    /// Binds the item.
    static let insertItem: some HotStatement<SlotItem> = SyncModule.hotStatement(
        """
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    )

    /// Removes an item by its key.
    /// Runs per deleted gap and per folded island item.
    /// Binds the sequence and the key.
    static let deleteItem: some HotStatement<Parameters<SequenceID, OrderKey>> = SyncModule.hotStatement(
        "DELETE FROM timeline_item WHERE sequence_id = ?1 AND order_key = ?2"
    )

    /// Inserts a gap row; a new gap is idle with no attempts.
    /// Runs per recorded gap.
    /// Sequence, backward token, forward token, cause.
    static let insertGap: some HotStatement<Parameters<SequenceID, String?, String?, GapCause>> = SyncModule.hotStatement(
        """
        INSERT INTO timeline_gap (sequence_id, backward_token, forward_token, cause, fill, attempts, last_failure,
                                  created_commit)
        VALUES (?1, ?2, ?3, ?4, 1, 0, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    )

    /// Rewrites a gap's sequence, tokens, cause and creation commit; its fill state is kept.
    /// Runs per gap a merge changes.
    /// Gap, sequence, backward token, forward token, cause, created commit.
    static let updateGap: some HotStatement<Parameters<GapID, SequenceID, String?, String?, GapCause, Int64>> = SyncModule.hotStatement(
        """
        UPDATE timeline_gap SET sequence_id = ?2, backward_token = ?3, forward_token = ?4, cause = ?5,
                                created_commit = ?6
        WHERE gap_id = ?1
        """
    )

    /// Removes a gap row.
    /// Runs per closed or coalesced gap.
    /// Binds the gap.
    static let deleteGap: some HotStatement<GapID> = SyncModule.hotStatement("DELETE FROM timeline_gap WHERE gap_id = ?1")

    /// Writes a room's live columns.
    /// Runs per sync merge.
    /// Room, live state, live epoch, and the amount `live_gap_seq` moves.
    static let updateLive: some HotStatement<Parameters<RoomNid, LiveState, Int64?, Int64>> = SyncModule.hotStatement(
        "UPDATE room_meta SET live_state = ?2, live_epoch = ?3, live_gap_seq = live_gap_seq + ?4 WHERE room_nid = ?1"
    )

    /// Stores an event the first time a batch carries it; an event already stored (fetched by ID, a relation
    /// source, an own event recorded by the send path) keeps its row and its first arrival (DC 7.6). Either way the
    /// event has now entered the timeline (`TimelineEntry.entered`), also when only a state block stored it before,
    /// which makes it an input of the relations index (DC 8.1).
    /// Runs per event of a batch.
    /// Event, room, sender, type, state key, timestamp, decode, raw bytes, their size, arrival.
    static let insertEventIfAbsent: some HotStatement<
        Parameters<EventNid, RoomNid, UserNid, String, String?, Int64, DecodeOutcome, [UInt8], Int64, Arrival>
    > = SyncModule.hotStatement(
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction,
                           redacted_by, raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 1, NULL, ?8, ?9, ?10, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), 2)
        ON CONFLICT (event_nid) DO UPDATE SET timeline_entry = 2 WHERE timeline_entry = 1
        """
    )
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
