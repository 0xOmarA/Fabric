internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// The merge's view of one room's timeline tables inside the writing transaction (DC 3.3).
///
/// Every read is an indexed point or neighbour lookup (primary key order of `timeline_item`, the unique
/// indexes on events and gaps), so a merge costs reads in proportion to its batch and to the islands it folds,
/// never to the room's history. Every write marks `timeline` for the room; a write that places an event also
/// marks the event (DC 7.3 step 6).
struct TimelineSlots {
    /// The room.
    let room: RoomId
    /// Its interned integer.
    let roomNid: RoomNid

    /// The room's main sequence, if one exists yet.
    func mainSequence(_ txn: borrowing WriteTransaction) throws(StoreFailure) -> SequenceID? {
        try txn.query(TimelineReadSQL.mainSequence, roomNid).first?.sequence
    }

    /// Where an event is placed, if it is placed in any sequence.
    func position(ofEvent event: EventNid, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotPosition? {
        try txn.query(ItemPositionQuery.ofEvent, event.value).first
    }

    /// Where a gap's item sits, if the gap exists.
    func position(ofGap gap: GapID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotPosition? {
        try txn.query(ItemPositionQuery.ofGap, gap.value).first
    }

    /// The first item after `order` in `sequence`.
    func item(after order: OrderKey, in sequence: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotItem? {
        try txn.query(NeighbourQuery.after, Parameters(sequence, order)).first
    }

    /// The last item before `order` in `sequence`.
    func item(before order: OrderKey, in sequence: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotItem? {
        try txn.query(NeighbourQuery.before, Parameters(sequence, order)).first
    }

    /// The newest item of a sequence.
    func last(of sequence: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotItem? {
        try txn.query(SequenceItemsQuery.last, sequence).first
    }

    /// The oldest item of a sequence.
    func first(of sequence: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotItem? {
        try txn.query(SequenceItemsQuery.first, sequence).first
    }

    /// The newest event item of a sequence.
    func newestEvent(of sequence: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> SlotItem? {
        try txn.query(SequenceItemsQuery.newestEvent, sequence).first
    }

    /// Every item of a sequence, oldest first; used only for islands.
    func items(of sequence: SequenceID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> [SlotItem] {
        try txn.query(SequenceItemsQuery.all, sequence)
    }

    /// A gap row; a gap item without its row is a broken store invariant.
    func gap(_ gap: GapID, _ txn: borrowing WriteTransaction) throws(StoreFailure) -> GapRecord {
        guard let record = try txn.query(TimelineReadSQL.gapByID, gap).first else {
            throw Self.invariant("gap item without its timeline_gap row")
        }
        return record
    }

    /// The room's timeline columns of `room_meta`; every room with a timeline has its row (DC 3.2).
    func meta(_ txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomTimelineMeta {
        guard let meta = try txn.query(TimelineReadSQL.roomMeta, roomNid).first else {
            throw Self.invariant("timeline merge into a room without room_meta")
        }
        return meta
    }

    /// Creates a sequence and returns its ID.
    func createSequence(_ role: SequenceRole, membershipEpoch: Int64, _ txn: inout WriteTransaction) throws(StoreFailure)
        -> SequenceID
    {
        try txn.execute(TimelineWriteSQL.insertSequence, Parameters(roomNid, role, membershipEpoch), effect: roomMark)
        return try insertedSequence(txn)
    }

    /// Removes a sequence row (an island folded into another sequence; its items are already moved).
    func deleteSequence(_ sequence: SequenceID, _ txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TimelineWriteSQL.deleteSequence, sequence, effect: roomMark)
    }

    /// Inserts an item; an event item also marks its event.
    func insert(_ item: SlotItem, event: EventId?, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let scopes: Set<DirtyScope> = event.map { [.room(room), .event(room, $0)] } ?? [.room(room)]
        try txn.execute(TimelineWriteSQL.insertItem, item, effect: .changes([.timeline: scopes]))
    }

    /// Removes the item at `order` of `sequence`.
    func deleteItem(at order: OrderKey, in sequence: SequenceID, _ txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TimelineWriteSQL.deleteItem, Parameters(sequence, order), effect: roomMark)
    }

    /// Creates a gap row and returns its ID; the caller inserts its item.
    func insertGap(in sequence: SequenceID, tokens: GapTokens, cause: GapCause, _ txn: inout WriteTransaction)
        throws(StoreFailure) -> GapID
    {
        try txn.execute(
            TimelineWriteSQL.insertGap, Parameters(sequence, tokens.backward?.rawValue, tokens.forward?.rawValue, cause), effect: roomMark)
        let raw = try insertedRowID(txn)
        do {
            return try GapID(raw)
        } catch {
            throw Self.invariant("timeline_gap insert returned rowid \(raw)")
        }
    }

    /// Rewrites a gap row's sequence, tokens, cause and creation commit.
    func update(_ record: GapRecord, _ txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            TimelineWriteSQL.updateGap,
            Parameters(
                record.id, record.sequence, record.tokens.backward?.rawValue, record.tokens.forward?.rawValue, record.cause,
                record.createdCommit),
            effect: roomMark)
    }

    /// Removes a gap row; the caller removes its item.
    func deleteGapRow(_ gap: GapID, _ txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TimelineWriteSQL.deleteGap, gap, effect: roomMark)
    }

    /// Stores an event row unless the event is already stored; a member event's accepted third-party invitation tokens
    /// are recorded either way (DC 9.9), so every timeline path (sync, scrollback, `/context`, fetches) records them.
    func store(_ event: BatchEvent, as nid: EventNid, arrival: Arrival, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let sender = try txn.intern(event.sender)
        let stateKey: String? =
            switch event.category {
            case .state(let key): key.rawValue
            case .message: nil
            }
        try txn.execute(
            TimelineWriteSQL.insertEventIfAbsent,
            Parameters(
                nid, roomNid, sender, event.type.rawValue, stateKey, event.originTimestamp.milliseconds, event.decode,
                event.raw, Int64(event.raw.count), arrival),
            effect: .changes([.timeline: [.event(room, event.id)]]))
        if event.type.rawValue == StateTypes.member, case .state = event.category {
            try AcceptedInviteTokens.record(memberEvent: event.raw, room: roomNid, roomId: room, in: &txn)
        }
    }

    /// Writes the room's live end and moves `live_gap_seq` by `gapSeqStep`.
    func updateLive(_ liveEnd: RoomLiveEnd, gapSeqStep: Int64, _ txn: inout WriteTransaction) throws(StoreFailure) {
        let columns: LiveColumns =
            switch liveEnd {
            case .continuous(let epoch): LiveColumns(state: .continuous, epoch: epoch)
            case .sealed: LiveColumns(state: .sealed, epoch: nil)
            }
        try txn.execute(TimelineWriteSQL.updateLive, Parameters(roomNid, columns.state, columns.epoch, gapSeqStep), effect: roomMark)
    }

    /// The mark of every structural write.
    private var roomMark: StatementEffect {
        .changes([.timeline: [.room(room)]])
    }

    /// The ID of the sequence row just inserted.
    private func insertedSequence(_ txn: borrowing WriteTransaction) throws(StoreFailure) -> SequenceID {
        let raw = try insertedRowID(txn)
        do {
            return try SequenceID(raw)
        } catch {
            throw Self.invariant("timeline_sequence insert returned rowid \(raw)")
        }
    }

    /// The rowid of the last insert on the writer connection.
    private func insertedRowID(_ txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        guard let rowID = try txn.query(TimelineReadSQL.lastRowID, NoBindings()).first else {
            throw Self.invariant("last_insert_rowid returned no row")
        }
        return rowID
    }

    /// A broken store invariant of the timeline tables.
    static func invariant(_ detail: String) -> StoreFailure {
        .constraint(ConstraintName(kind: .storeInvariant, detail: detail))
    }
}

/// The two live columns of `room_meta`, pinned together by the table's `CHECK`.
private struct LiveColumns {
    /// `live_state`.
    let state: LiveState
    /// `live_epoch`, present exactly when continuous.
    let epoch: Int64?
}
