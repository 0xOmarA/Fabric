package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore

/// Thread history outside the stream (DC 8.5): fills of thread gaps through `/relations`, and the thread list
/// through `/threads`.
///
/// A thread gap (`thread_gap`) holds the newer side as `from_token` (a sync `next_batch` or a relations
/// `next_batch`) and the older side as `to_token` when known; sync tokens are valid `from` and `to` of
/// `/relations` (relations.yaml). A fill asks `GET /rooms/{roomId}/relations/{root}/m.thread?dir=b` with them,
/// stores the replies unplaced in the room (the room's own order places them when its pagination reaches them),
/// and places them in the thread's order right before the gap's newer side, oldest first. The gap closes when
/// the page reaches a reply already placed on its older side, or when `next_batch` is absent (the bound or the
/// thread's first reply was reached); otherwise it takes `next_batch` as its newer side. The commit checks that
/// the gap still has the tokens the request used (Law 19).
///
/// The thread list stores each root and the relating events bundled in it (the latest reply), which feed
/// `thread_summary` through the relations index; its order is the summaries' activity, never timestamps.
///
/// ```swift
/// let filled = try await threads.fill(gap, trace: .random())
/// let page = try await threads.threadList(of: room, from: nil, trace: .random())
/// ```
package struct ThreadLoader: Sendable {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The store's readers.
    private let readers: ReaderPool
    /// The writer of thread pages.
    private let writer: FencedWriter
    /// The follow-up writes of stored events.
    private let settlement: FetchedEventSettlement

    /// A loader for `account`'s store.
    package init(sender: any RequestSender, account: AccountKey, readers: ReaderPool, writer: FencedWriter, settlement: FetchedEventSettlement) {
        self.sender = sender
        scope = .account(account)
        self.readers = readers
        self.writer = writer
        self.settlement = settlement
    }

    /// Fills one page of a thread gap.
    package func fill(_ gap: ThreadGapID, trace: TraceID) async throws(ThreadFillFailure) -> ThreadFill {
        let target: ThreadGapTarget
        do {
            guard let read = try await readers.read({ snapshot throws(StoreFailure) in try ThreadGapTarget.read(gap, in: snapshot) }).value else {
                return .gapGone
            }
            target = read
        } catch {
            throw .store(error)
        }
        let received: Received<GetRelatingEventsWithRelTypeResponse>
        do {
            received = try await sender.read(
                GetRelatingEventsWithRelType(
                    roomId: target.room, eventId: target.root, relType: "m.thread", from: target.from, to: target.to, limit: Self.pageSize,
                    dir: .b), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: ContinuousClock.now, receivedAt: received.receivedAt)
        do {
            return try await writer.write(.pagination(trace, .visibleGap(target.room)), context: context) { txn throws(StoreFailure) in
                guard let current = try ThreadGapTarget.read(gap, in: txn), current.from == target.from, current.to == target.to else {
                    return .discardedStale
                }
                let sorted = ReceivedRoomEvents(received.value.chunk, room: target.room, wireOrder: .newestFirst, arrival: .pagination)
                try settlement.storeUnplaced(sorted, members: [], in: &txn)
                return try ThreadPlacement.place(sorted, into: current, next: received.value.nextBatch, in: &txn)
            }.value
        } catch {
            throw .store(error)
        }
    }

    /// One page of the room's thread list: the roots, stored with the events bundled in them.
    package func threadList(of room: RoomId, from token: PaginationToken?, trace: TraceID) async throws(ThreadFillFailure) -> ThreadListPage {
        let received: Received<GetThreadRootsResponse>
        do {
            received = try await sender.read(
                GetThreadRoots(roomId: room, include: .all, limit: Self.pageSize, from: token), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let sorted = ReceivedRoomEvents(received.value.chunk, room: room, wireOrder: .oldestFirst, arrival: .fetchedById)
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: ContinuousClock.now, receivedAt: received.receivedAt)
        do {
            _ = try await writer.write(.pagination(trace, .visibleGap(room)), context: context) { txn throws(StoreFailure) in
                try settlement.storeUnplaced(sorted, members: [], in: &txn)
            }
        } catch {
            throw .store(error)
        }
        return ThreadListPage(roots: sorted.ids, next: received.value.nextBatch.flatMap { try? PaginationToken($0) })
    }

    /// The `limit` of a thread page.
    private static let pageSize: Int64 = 50
}

/// A `thread_gap` row's ID.
package struct ThreadGapID: Sendable, Hashable, CustomStringConvertible {
    /// The rowid.
    package let value: Int64

    /// Validates a positive rowid.
    package init(_ value: Int64) throws(TimelineRowIDError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// `thread-gap#<id>`.
    package var description: String { "thread-gap#\(value)" }
}

/// What one thread fill did.
package enum ThreadFill: Sendable, Equatable {
    /// Replies were placed; the gap closed or moved its newer side.
    case placed(replies: Int, gap: ThreadGapAfterFill)
    /// The gap no longer exists.
    case gapGone
    /// The gap's tokens changed while the request ran: nothing was written.
    case discardedStale
}

/// A thread gap after a fill.
package enum ThreadGapAfterFill: Sendable, Equatable {
    /// Closed.
    case closed
    /// Open, with its newer side moved to the page's `next_batch`.
    case open
}

/// One page of a thread list.
package struct ThreadListPage: Sendable, Equatable {
    /// The roots, in the server's order.
    package let roots: [EventId]
    /// The token of the next page, when there is one.
    package let next: PaginationToken?
}

/// Why a thread request failed.
package enum ThreadFillFailure: Error, Sendable, Equatable {
    /// The request failed.
    case network(NetworkFailure)
    /// The store could not be read or written.
    case store(StoreFailure)
}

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
    /// Places `sorted`'s replies not yet in the thread and closes or moves the gap.
    static func place(_ sorted: ReceivedRoomEvents, into target: ThreadGapTarget, next: String?, in txn: inout WriteTransaction) throws(StoreFailure)
        -> ThreadFill
    {
        let marks = StatementEffect.changes([.timeline: [.room(target.room), .thread(target.room, root: target.root)]])
        var unknown: [EventNid] = []
        var reachedOlderSide = false
        for event in sorted.ids {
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
        let upper = try txn.query(ThreadNextKeyQuery.after, Parameters(target.rootNid, target.key)).first
        if !unknown.isEmpty {
            let keys: [OrderKey]
            do {
                keys = try OrderKey.between(.key(target.key), upper.map(KeyBound.key) ?? .open, count: unknown.count, packing: .againstUpper)
            } catch {
                throw TimelineSlots.invariant("thread order key allocation failed: \(error)")
            }
            for (event, key) in zip(unknown, keys) {
                try txn.execute(ThreadItemInsert.event, Parameters(target.rootNid, key, event), effect: marks)
            }
        }
        guard !reachedOlderSide, let next, let token = try? PaginationToken(next) else {
            try txn.execute(ThreadGapItemDelete.byGap, Parameters(target.rootNid, target.key), effect: marks)
            try txn.execute(ThreadGapDelete.byID, target.gap.value, effect: marks)
            return .placed(replies: unknown.count, gap: .closed)
        }
        try txn.execute(ThreadGapFromUpdate.byID, Parameters(token.rawValue, target.gap.value), effect: marks)
        return .placed(replies: unknown.count, gap: .open)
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
