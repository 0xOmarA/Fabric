internal import FabricCore
internal import FabricStore

/// Decides, for one room's update, which scopes to count again and which newly placed events to add
/// (DC 11.4; the rules are listed on `RoomCountUpdate`).
///
/// Events placed by this transaction are found from their marks in one statement each, which also says
/// whether they sit in the room's main sequence; one more statement checks that nothing older lies after the
/// oldest of them, so the batch was appended at the live end. Events placed anywhere else rebuild the room.
struct RoomCountPlan {
    /// The room's marks.
    let marks: RoomMarks
    /// The room.
    let room: RoomNid
    /// The room's stored timeline rows.
    let rows: [TimelineScope: UnreadRow]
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
            scopes.formUnion(rows.filter { !$0.value.isCertainBesidesCap }.keys)
        }
        var appends: [TimelineScope: [ScopeEvent]] = [:]
        let placed = try placedEvents(in: txn)
        if let oldest = placed.events.min(by: { $0.key < $1.key }), let main = placed.main {
            guard case .atLiveEnd(let appended) = try LiveEndTail.check(main: main, from: oldest.key, pending: pending, in: txn) else {
                return .rebuild
            }
            if appended == .withGap {
                scopes.formUnion(rowedScopes)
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
        return .incremental(rescan: scopes, appends: appends)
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

/// Checks that a transaction's placements were appended at the live end of a main sequence.
enum LiveEndTail {
    /// Whether every item from `key` (the oldest placed event) to the end was inserted by this transaction,
    /// and whether a gap is among them or right before them (the gap a limited batch records before its first
    /// event, DC 7.3 step 4).
    static func check(main: SequenceID, from key: OrderKey, pending: Int64, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> TailPlacement
    {
        let items = try txn.query(TailItemsQuery.fromItemBefore, Parameters(main, key))
        guard items.dropFirst().allSatisfy({ $0.insertedCommit == pending }) else {
            return .elsewhere
        }
        let appendedGap = items.contains { $0.kind == .gap && $0.insertedCommit == pending }
        return .atLiveEnd(appendedGap ? .withGap : .eventsOnly)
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
    /// A gap too (a limited batch).
    case withGap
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
        SELECT kind, inserted_commit FROM timeline_item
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

    /// Decodes `kind, inserted_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.code(ItemKind.self, 0)
        insertedCommit = try row.int64(1)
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
