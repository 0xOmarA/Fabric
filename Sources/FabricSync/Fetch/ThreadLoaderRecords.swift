package import FabricCore
package import FabricStore

// The records of thread fills (DC 8.5): the gap a fill targets, the placement of a page of replies before the
// gap's newer side, and the rows and statements of `thread_gap` and `thread_item` they read and write.

/// A thread gap as a fill sees it.
struct ThreadGapTarget: Sendable, Equatable {
    /// The gap.
    let gap: ThreadGapID
    /// The thread's root integer.
    let rootNid: EventNid
    /// The root.
    let root: EventId
    /// The room.
    let room: RoomId
    /// The newer side.
    let from: PaginationToken
    /// The older side, when known.
    let to: PaginationToken?
    /// The gap item's key.
    let key: OrderKey

    /// The gap in a snapshot or transaction; `nil` when it no longer exists.
    static func read<T: RoomStateQuerying & ~Copyable>(_ gap: ThreadGapID, in store: borrowing T) throws(StoreFailure) -> ThreadGapTarget? {
        guard let row = try store.query(ThreadGapRowQuery.byID, gap.value).first, let key = try store.query(ThreadGapKeyQuery.of, Parameters(row.root, gap.value)).first,
            let root = try store.query(EventIDQuery.byNid, row.root).first, let room = try store.query(EventRoomQuery.byNid, row.root).first
        else {
            return nil
        }
        do {
            return ThreadGapTarget(
                gap: gap, rootNid: row.root, root: try EventId(root), room: try RoomId(room), from: try PaginationToken(row.from),
                to: try row.to.map(PaginationToken.init), key: key)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "thread_gap", defect: .outOfRange))
        }
    }
}

/// Places a page of replies before a thread gap's newer side.
enum ThreadPlacement {
    /// Places `sorted`'s replies not yet in the thread and closes or moves the gap; a page that places nothing and
    /// names the gap's own newer side as its `next_batch` leaves the gap as it was (DC 7.4 "Progress required").
    static func place(_ sorted: ReceivedRoomEvents, into target: ThreadGapTarget, next: String?, in txn: inout WriteTransaction) throws(StoreFailure)
        -> ThreadFill
    {
        try place(sorted.ids, into: target, next: next, in: &txn)
    }

    /// Places the stored `replies`, oldest first, that are not yet in the thread and closes or moves the gap.
    static func place(_ replies: [EventId], into target: ThreadGapTarget, next: String?, in txn: inout WriteTransaction) throws(StoreFailure)
        -> ThreadFill
    {
        let marks = fillMarks(of: target)
        var unknown: [EventNid] = []
        var reachedOlderSide = false
        for event in replies {
            guard case .interned(let reference) = try txn.lookup(event) else {
                continue
            }
            if let slot = try txn.query(ThreadSlotByEventQuery.of, reference.nid).first {
                if slot.root == target.rootNid, slot.key < target.key {
                    reachedOlderSide = true
                    unknown = []
                }
                continue
            }
            unknown.append(reference.nid)
        }
        try insert(unknown, before: target, marks: marks, in: &txn)
        guard !reachedOlderSide, let next, let token = try? PaginationToken(next) else {
            try close(target, marks: marks, in: &txn)
            return .placed(replies: unknown.count, gap: .closed)
        }
        guard !unknown.isEmpty || token != target.from else {
            return .noProgress
        }
        try txn.execute(ThreadGapFromUpdate.byID, Parameters(token.rawValue, target.gap.value), effect: marks)
        return .placed(replies: unknown.count, gap: .open)
    }

    /// Inserts `events`, in order, right before the gap's newer side.
    static func insert(_ events: [EventNid], before target: ThreadGapTarget, marks: StatementEffect, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard !events.isEmpty else {
            return
        }
        let upper = try txn.query(ThreadNextKeyQuery.after, Parameters(target.rootNid, target.key)).first
        let keys: [OrderKey]
        do {
            keys = try OrderKey.between(.key(target.key), upper.map(KeyBound.key) ?? .open, count: events.count, packing: .againstUpper)
        } catch {
            throw TimelineSlots.invariant("thread order key allocation failed: \(error)")
        }
        for (event, key) in zip(events, keys) {
            try txn.execute(ThreadItemInsert.event, Parameters(target.rootNid, key, event), effect: marks)
        }
    }

    /// Deletes the gap's item and row.
    static func close(_ target: ThreadGapTarget, marks: StatementEffect, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(ThreadGapItemDelete.byGap, Parameters(target.rootNid, target.key), effect: marks)
        try txn.execute(ThreadGapDelete.byID, target.gap.value, effect: marks)
    }

    /// The marks a fill of `target` makes.
    static func fillMarks(of target: ThreadGapTarget) -> StatementEffect {
        StatementEffect.changes([
            .timeline: [.room(target.room), .thread(target.room, root: target.root)],
            .searchCoverage: [.room(target.room)],
        ])
    }
}

/// One `thread_gap` row.
private struct ThreadGapRow: Sendable, SQLRowDecodable {
    /// The root.
    let root: EventNid
    /// `from_token`.
    let from: String
    /// `to_token`.
    let to: String?

    /// Decodes `root_nid, from_token, to_token`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        root = try row.eventNid(0)
        from = try row.text(1)
        to = try row.optionalText(2)
    }
}

/// A reply's slot in a thread.
private struct ThreadSlot: Sendable, SQLRowDecodable {
    /// The thread's root.
    let root: EventNid
    /// The key.
    let key: OrderKey

    /// Decodes `root_nid, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        root = try row.eventNid(0)
        key = try row.orderKey(1)
    }
}

/// Reads a thread gap row.
private enum ThreadGapRowQuery: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The row.
    typealias Row = ThreadGapRow

    /// The SQL.
    var sql: StaticString { "SELECT root_nid, from_token, to_token FROM thread_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a thread gap item's key.
private enum ThreadGapKeyQuery: StoreQuery {
    /// Within its thread.
    case of

    /// Root, gap.
    typealias Bindings = Parameters<EventNid, Int64>
    /// The key.
    typealias Row = OrderKey

    /// The SQL; the primary key's root prefix bounds the search to one thread.
    var sql: StaticString { "SELECT order_key FROM thread_item WHERE root_nid = ?1 AND gap_id = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The key of the item after a key in a thread.
private enum ThreadNextKeyQuery: StoreQuery {
    /// The next item.
    case after

    /// Root, key.
    typealias Bindings = Parameters<EventNid, OrderKey>
    /// The key.
    typealias Row = OrderKey

    /// The SQL.
    var sql: StaticString { "SELECT order_key FROM thread_item WHERE root_nid = ?1 AND order_key > ?2 ORDER BY order_key LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A reply's thread slot.
private enum ThreadSlotByEventQuery: StoreQuery {
    /// By event.
    case of

    /// The event.
    typealias Bindings = EventNid
    /// The slot.
    typealias Row = ThreadSlot

    /// The SQL; the unique event index answers it.
    var sql: StaticString { "SELECT root_nid, order_key FROM thread_item WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The ID of an interned event.
private enum EventIDQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The ID text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT event_id FROM event_ref WHERE event_nid = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// The room an event was first received in.
private enum EventRoomQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The room ID text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT r.room_id FROM event_ref e JOIN room_ref r ON r.room_nid = e.room_nid WHERE e.event_nid = ?1" }
    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}

/// Inserts a reply into a thread.
private enum ThreadItemInsert: StoreStatement {
    /// An event item.
    case event

    /// Root, key, event.
    typealias Bindings = Parameters<EventNid, OrderKey, EventNid>

    /// The SQL.
    var sql: StaticString { "INSERT INTO thread_item (root_nid, order_key, kind, event_nid, gap_id) VALUES (?1, ?2, 1, ?3, NULL)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes a closed thread gap's item.
private enum ThreadGapItemDelete: StoreStatement {
    /// By root and key.
    case byGap

    /// Root, key.
    typealias Bindings = Parameters<EventNid, OrderKey>

    /// The SQL.
    var sql: StaticString { "DELETE FROM thread_item WHERE root_nid = ?1 AND order_key = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes a closed thread gap's row.
private enum ThreadGapDelete: StoreStatement {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM thread_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Moves a thread gap's newer side.
private enum ThreadGapFromUpdate: StoreStatement {
    /// By ID.
    case byID

    /// Token, gap.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE thread_gap SET from_token = ?1 WHERE gap_id = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Order keys decode from one-column rows.
extension OrderKey: SQLRowDecodable {
    /// Decodes `order_key`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.orderKey(0)
    }
}
