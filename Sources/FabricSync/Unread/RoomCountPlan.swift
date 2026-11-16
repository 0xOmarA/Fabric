internal import FabricCore
internal import FabricStore

/// Decides, for one room's update, which scopes to count again and which newly placed events to add
/// (DC 11.4; the rules are listed on `RoomCountUpdate`).
///
/// Events placed by this transaction are found from their marks in one statement each, which also says
/// whether they sit in the room's main sequence; one more statement checks that nothing older lies after the
/// oldest of them, so the batch was appended at the live end. Events placed anywhere else rebuild the room.
///
/// Nothing here reads the room's run of unread events: a timeline change counts a row again only when the row
/// cannot take the change as a delta (`AddableRows`), so a new event costs the same at 10 and at 10,000 unread.
///
/// A change of the room's timeline that placed no event in main counts every row again. `AddableRows` judges a row by
/// its own oldest gap, which only appends at the live end leave in place, and such a change can put a gap after a
/// position without placing anything: an eviction replaces pages before main's read position with a gap, which lies
/// after the position of a thread whose own receipt is older (a `thread_id: main` receipt moves only main's), and a
/// limited batch holding no event records its gap with nothing to add. These changes come from compaction, paging
/// and empty limited batches, never from a new message, and each recount is bounded by its walk.
struct RoomCountPlan {
    /// The room's marks.
    let marks: RoomMarks
    /// The room.
    let room: RoomNid
    /// The room's stored timeline rows.
    let rows: [TimelineScope: UnreadRow]
    /// The scopes whose stored rows take events appended at the live end as deltas.
    let addable: Set<TimelineScope>
    /// The commit being built.
    let pending: Int64
    /// The account's user, when interned.
    let own: UserNid?
    /// The account, whose own member state key names the join term's chain start.
    let account: UserId

    /// The plan.
    func decide(in txn: borrowing WriteTransaction) throws(StoreFailure) -> ScopePlan {
        if marks.levels.contains(.membership), try ownMemberStateWritten(in: txn) {
            return .rebuild
        }
        var scopes = Set<TimelineScope>()
        let rowedScopes = Set(rows.keys)
        if marks.levels.contains(.receipts) {
            scopes.formUnion(rowedScopes)
        }
        for root in marks.receiptThreads {
            if case .interned(let reference) = try txn.lookup(root) {
                scopes.insert(.thread(root: reference.nid))
            }
        }
        if marks.levels.contains(.timeline) || !marks.timelineEvents.isEmpty {
            scopes.formUnion(rowedScopes.subtracting(addable))
        }
        var appends: [TimelineScope: [ScopeEvent]] = [:]
        var appendedGap: GapID?
        let placed = try placedEvents(in: txn)
        if marks.levels.contains(.timeline), placed.main == nil {
            scopes.formUnion(rowedScopes)
        }
        if let oldest = placed.events.min(by: { $0.key < $1.key }), let main = placed.main {
            guard case .atLiveEnd(let appended) = try LiveEndTail.check(main: main, from: oldest.key, pending: pending, in: txn) else {
                /* Placed elsewhere: a page of older history, or a fold. A page lying wholly at or before the read position
                   of every event's own scope changes no count, so it is no reason to count anything again; the room's
                   other marks (an own receipt it resolved, a redaction or a thread it brought) are handled below as for
                   any transaction. Anything else rebuilds the room. */
                guard try HistoryPage.liesBeforeEveryPosition(placed.events, room: room, account: account, in: txn) else {
                    return .rebuild
                }
                return try decideRest(scopes: scopes, appends: [:], appendedGap: nil, in: txn)
            }
            if case .withGap(let gap) = appended {
                appendedGap = gap
            }
            for event in placed.events {
                switch (event.sender == own, event.category) {
                case (true, .message):
                    scopes.insert(event.scope)
                case (true, .state) where event.type == StateTypes.member:
                    scopes.formUnion(rowedScopes)
                case (true, .state):
                    break
                case (false, _):
                    appends[event.scope, default: []].append(event)
                }
            }
        }
        return try decideRest(scopes: scopes, appends: appends, appendedGap: appendedGap, in: txn)
    }

    /// The rest of the plan, once the placed events are classified: the scopes of events placed before this transaction
    /// whose decryption, redaction or thread changed are counted again too.
    private func decideRest(
        scopes rescan: Set<TimelineScope>, appends: [TimelineScope: [ScopeEvent]], appendedGap: GapID?, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> ScopePlan {
        var scopes = rescan
        for event in marks.changedEvents.subtracting(marks.timelineEvents) {
            if let scope = try earlierScope(of: event, in: txn) {
                scopes.insert(scope)
            }
        }
        for event in marks.relationEvents.subtracting(marks.timelineEvents) {
            if case .thread(let root) = try earlierScope(of: event, in: txn), try movedIntoThread(event, in: txn) {
                scopes.formUnion([.main, .thread(root: root)])
            }
        }
        return .incremental(IncrementalPlan(rescan: scopes, appends: appends, appendedGap: appendedGap))
    }

    /// Whether this transaction wrote the room's own member state key. The join term starts at that key's event
    /// (`JoinTerm`), so a write that names an own join a page placed earlier (a lazy server's member list, read after
    /// the join's page) moves every scope's position although no event is placed; a write naming a join that is not
    /// placed can move it back, past events of threads that have no row, so the room is rebuilt (DC 11.4).
    private func ownMemberStateWritten(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try txn.query(StateRowQuery.byKey, Parameters(room, StateTypes.member, account.rawValue)).first?.writtenCommit.value == pending
    }

    /// The marked events this transaction placed in the room's main sequence, with that sequence.
    private func placedEvents(in txn: borrowing WriteTransaction) throws(StoreFailure) -> PlacedEvents {
        var events: [ScopeEvent] = []
        var main: SequenceID?
        for event in marks.timelineEvents {
            guard let row = try txn.query(PlacedEventQuery.byID, Parameters(event, room)).first, row.role == .main,
                row.item.insertedCommit == pending, case .event(let placed) = row.item.content
            else {
                continue
            }
            main = row.sequence
            events.append(placed)
        }
        return PlacedEvents(events: events, main: main)
    }

    /// The scope of an event placed in main before this transaction, or nil when it is not.
    private func earlierScope(of event: EventId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> TimelineScope? {
        guard let row = try txn.query(PlacedEventQuery.byID, Parameters(event, room)).first, row.role == .main,
            row.item.insertedCommit != pending, case .event(let placed) = row.item.content
        else {
            return nil
        }
        return placed.scope
    }

    /// Whether a threaded event's thread became known in this transaction: its relation chain (at most three
    /// hops, spec threading) reaches an event first stored by this transaction. Otherwise its assignment was
    /// already a thread and only its relation outputs (a reaction, an edit) changed.
    private func movedIntoThread(_ event: EventId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let reference) = try txn.lookup(event) else {
            return false
        }
        var current = reference.nid
        for _ in 0..<3 {
            guard let parent = try txn.query(RelationParentQuery.ofEvent, current).first else {
                return false
            }
            if parent.targetFirstCommit == pending {
                return true
            }
            current = parent.target
        }
        return false
    }
}

/// The events a transaction placed in a room's main sequence.
private struct PlacedEvents {
    /// The events.
    let events: [ScopeEvent]
    /// The main sequence, when any event was placed.
    let main: SequenceID?
}

/// Whether the events a transaction placed somewhere other than the live end (a page of older history) lie wholly at or
/// before the read position of each event's own scope (main, or the thread it belongs to), so that they change no count
/// (DC 11.4): a page of history must not cost a recount of the room, which walks up to the cap of 1,000 counted events
/// (2026-11-16: about 44,000 statement steps for each page while scrolling back).
///
/// The bound is the greatest of the scope's receipt and own-join terms (`ScopeWalk.bound(for:)`); the effective position
/// is that or later (an own message after it), so an event at or below the bound is read whatever the position is. It
/// says no when it cannot tell, and the room is then rebuilt:
/// - a scope with no bound (no resolved own receipt and no own join placed): its position may lie before the page;
/// - an event above its scope's bound, which straddles or follows the position (a thread whose own position lies below
///   main's is judged by its own);
/// - the own join placed by this transaction: the join term then starts at the page and may move every position
///   although no receipt changed. An own receipt the page resolved marks `receipts`, which counts every row again.
enum HistoryPage {
    /// Whether every event of `events`, placed in `room`'s main sequence by this transaction, lies at or before its
    /// scope's read position.
    static func liesBeforeEveryPosition(_ events: [ScopeEvent], room: RoomNid, account: UserId, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        let walk = try ScopeWalk.prepare(room: room, account: account, in: txn)
        if case .at(_, let joinEvent) = walk.join, events.contains(where: { $0.nid == joinEvent }) {
            return false
        }
        var bounds: [TimelineScope: EffectiveReadPosition] = [:]
        for event in events {
            let bound: EffectiveReadPosition
            if let known = bounds[event.scope] {
                bound = known
            } else {
                guard let found = walk.bound(for: event.scope) else {
                    return false
                }
                bounds[event.scope] = found
                bound = found
            }
            guard event.key <= bound.key else {
                return false
            }
        }
        return true
    }
}

/// Checks that a transaction's placements were appended at the live end of a main sequence.
enum LiveEndTail {
    /// Whether every item from `key` (the oldest placed event) to the end was inserted by this transaction,
    /// and the oldest gap among them or right before them (the gap a limited batch records before its first
    /// event, DC 7.3 step 4).
    /// An item after the oldest placed event that an earlier transaction inserted says the placements are elsewhere (a
    /// page, a fold) after one row of the sequence's key index; only then are the items to the end read, which for a live-end
    /// append are the batch's own. Before 2026-11-16 a page at the far end read every item of the room up to the live end
    /// here, about six statement steps per stored item.
    static func check(main: SequenceID, from key: OrderKey, pending: Int64, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> TailPlacement
    {
        guard try txn.query(EarlierItemAfterQuery.first, Parameters(main, key, pending)).isEmpty else {
            return .elsewhere
        }
        let items = try txn.query(TailItemsQuery.fromItemBefore, Parameters(main, key))
        guard items.dropFirst().allSatisfy({ $0.insertedCommit == pending }) else {
            return .elsewhere
        }
        guard let gap = items.first(where: { $0.insertedCommit == pending && $0.gap != nil })?.gap else {
            return .atLiveEnd(.eventsOnly)
        }
        return .atLiveEnd(.withGap(gap))
    }
}

/// Where this transaction's placements are.
enum TailPlacement {
    /// All after the previous newest item.
    case atLiveEnd(AppendedItems)
    /// Some elsewhere.
    case elsewhere
}

/// What a live-end append holds besides events.
enum AppendedItems: Equatable {
    /// Events only.
    case eventsOnly
    /// A gap too (a limited batch): the oldest one appended.
    case withGap(GapID)
}

/// One placed event by ID within a room, with its slot's sequence and role.
enum PlacedEventQuery: StoreQuery {
    /// By event ID and room.
    case byID

    /// The event ID and the room.
    typealias Bindings = Parameters<EventId, RoomNid>
    /// The event with its slot.
    typealias Row = PlacedEventRow

    /// The SQL; the first thirteen columns match `MainItemsNewestQuery`. `ti.event_nid IS NOT NULL` lets SQLite
    /// use the partial index `timeline_item_event` without reading the bound value, so the statement is never
    /// re-prepared at rebinding.
    var sql: StaticString {
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode, s.role, ti.sequence_id
        FROM event_ref AS r
        JOIN timeline_item AS ti ON ti.event_nid = r.event_nid AND ti.event_nid IS NOT NULL
        JOIN event AS e ON e.event_nid = r.event_nid
        JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id
        LEFT JOIN event_thread AS et ON et.event_nid = r.event_nid
        WHERE r.event_id = ?1 AND s.room_nid = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per marked event.
    var heat: StatementHeat { .hot }
}

/// A placed event with its slot.
struct PlacedEventRow: Sendable, SQLRowDecodable {
    /// The event as the walk reads it.
    let item: ScopeItemRow
    /// The sequence's role.
    let role: SequenceRole
    /// The sequence.
    let sequence: SequenceID

    /// Decodes the walk's columns, then `role, sequence_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        item = try ScopeItemRow(row: row)
        role = try row.code(SequenceRole.self, 13)
        sequence = try row.sequenceID(14)
    }
}

/// Whether a sequence holds, after a key, an item an earlier transaction inserted: the first such item in key order.
enum EarlierItemAfterQuery: StoreQuery {
    /// The first one.
    case first

    /// The sequence, the key, the commit being built.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64>
    /// A marker column.
    typealias Row = Int64

    /// The SQL; a range of the sequence's key index from the key, stopping at the first item of another commit.
    var sql: StaticString {
        """
        SELECT 1 FROM timeline_item WHERE sequence_id = ?1 AND order_key > ?2 AND inserted_commit <> ?3 ORDER BY order_key LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per batch that placed events.
    var heat: StatementHeat { .hot }
}

/// The items of a sequence from the item just before a key to the end, oldest first.
enum TailItemsQuery: StoreQuery {
    /// From the newest item older than the key on (from the key itself when nothing is older).
    case fromItemBefore

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, OrderKey>
    /// One item.
    typealias Row = TailItemRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT kind, inserted_commit, gap_id FROM timeline_item
        WHERE sequence_id = ?1
          AND order_key >= coalesce((SELECT max(order_key) FROM timeline_item WHERE sequence_id = ?1 AND order_key < ?2), ?2)
        ORDER BY order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per batch that placed events.
    var heat: StatementHeat { .hot }
}

/// One item of a sequence's tail.
struct TailItemRow: Sendable, SQLRowDecodable {
    /// What the item is.
    let kind: ItemKind
    /// The commit that inserted it.
    let insertedCommit: Int64
    /// The gap a gap item holds.
    let gap: GapID?

    /// Decodes `kind, inserted_commit, gap_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(ItemKind.self, 0)
        insertedCommit = try row.int64(1)
        gap = kind == .gap ? try row.gapID(2) : nil
    }
}

/// Reads the thread assignment of one event.
enum EventThreadQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The assignment.
    typealias Row = EventThreadRow

    /// The SQL.
    var sql: StaticString { "SELECT thread, root_nid FROM event_thread WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per changed event.
    var heat: StatementHeat { .hot }
}

/// One thread assignment.
struct EventThreadRow: Sendable, SQLRowDecodable {
    /// The scope it puts the event in (unresolved events count in main).
    let scope: TimelineScope

    /// Decodes `thread, root_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        switch try row.code(ThreadAssignmentKind.self, 0) {
        case .main, .unresolved: scope = .main
        case .thread: scope = .thread(root: try row.eventNid(1))
        }
    }
}
