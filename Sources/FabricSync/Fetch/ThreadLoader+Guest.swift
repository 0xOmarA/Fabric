internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

// A guest's thread fill (DC 9.10 "Thread gaps"): `/relations` is not on `guest_access.md`'s list, so a gap closes from
// `main`'s stored rows when `main` holds its span, and is otherwise filled through `/messages`, each page committed with
// the token check of a `/relations` page. The 10-request bound per demand is the `PaginationController`'s (DC 7.4).

extension ThreadLoader {
    /// Fills one step of a guest's thread gap: from `main`'s stored rows with no request when `main` holds the span,
    /// otherwise one `/messages` page.
    func fillThroughRoomMessages(_ gap: ThreadGapID, trace: TraceID) async throws(ThreadFillFailure) -> ThreadFill {
        let target: ThreadGapTarget
        let span: [EventNid]?
        do {
            let read = try await readers.read { snapshot throws(StoreFailure) -> GuestGapRead? in
                guard let target = try ThreadGapTarget.read(gap, in: snapshot) else {
                    return nil
                }
                return GuestGapRead(target: target, span: try StoredThreadSpan.replies(of: target, in: snapshot))
            }.value
            guard let read else {
                return .gapGone
            }
            target = read.target
            span = read.span
        } catch {
            throw .store(error)
        }
        if span != nil {
            return try await closeFromStoredRows(target)
        }
        return try await fillPage(target, trace: trace)
    }

    /// Closes `target` with the stored replies `main` holds between its sides, read again in the transaction.
    private func closeFromStoredRows(_ target: ThreadGapTarget) async throws(ThreadFillFailure) -> ThreadFill {
        let now = time.continuousNow
        do {
            return try await writer.write(.pagination(.random(), .visibleGap(target.room)), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
                txn throws(StoreFailure) in
                guard let current = try ThreadGapTarget.read(target.gap, in: txn), current.from == target.from, current.to == target.to else {
                    return .discardedStale
                }
                guard let replies = try StoredThreadSpan.replies(of: current, in: txn) else {
                    return .discardedStale
                }
                let marks = ThreadPlacement.fillMarks(of: current)
                try ThreadPlacement.insert(replies, before: current, marks: marks, in: &txn)
                try ThreadPlacement.close(current, marks: marks, in: &txn)
                return .closedFromStoredRows(replies: replies.count)
            }.value
        } catch {
            throw .store(error)
        }
    }

    /// Asks one `/messages` page of the gap's span and places its replies of the thread.
    private func fillPage(_ target: ThreadGapTarget, trace: TraceID) async throws(ThreadFillFailure) -> ThreadFill {
        let received: Received<GetRoomEventsResponse>
        do {
            received = try await sender.read(
                GetRoomEvents(roomId: target.room, dir: .b, from: target.from, to: target.to, limit: Self.messagesPageSize, filter: Self.lazyMembers),
                scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let replies = received.value.chunk.filter { Self.relates($0, toThreadOf: target.root) }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        do {
            return try await writer.write(.pagination(trace, .visibleGap(target.room)), context: context) { txn throws(StoreFailure) in
                guard let current = try ThreadGapTarget.read(target.gap, in: txn), current.from == target.from, current.to == target.to else {
                    return .discardedStale
                }
                let sorted = ReceivedRoomEvents(replies, room: target.room, wireOrder: .newestFirst, arrival: .pagination)
                try settlement.storeUnplaced(sorted, members: [], in: &txn)
                return try ThreadPlacement.place(sorted, into: current, next: received.value.end, in: &txn)
            }.value
        } catch {
            throw .store(error)
        }
    }

    /// Whether `event` relates to `root` by `m.thread` (`m.relates_to` is cleartext on encrypted events too).
    private static func relates(_ event: ReceivedEvent, toThreadOf root: EventId) -> Bool {
        guard case .valid(let envelope, _) = event.event, case .present(let relatesTo) = RelatesTo.read(from: envelope.content),
            case .thread(let target, _)? = relatesTo.relation
        else {
            return false
        }
        return target == root
    }

    /// The `limit` of a guest's `/messages` page: 10 requests read at most 1,000 room events.
    static let messagesPageSize: Int64 = 100
    /// The inline filter: members lazy-loaded, as `main`'s pages ask.
    static let lazyMembers = "{\"lazy_load_members\":true}"
}

/// A guest gap and whether `main` holds its span.
private struct GuestGapRead: Sendable {
    /// The gap.
    let target: ThreadGapTarget
    /// The stored replies of the span, `nil` when `main` does not hold it.
    let span: [EventNid]?
}

/// Whether `main` holds a thread gap's span, and the replies it holds there (DC 9.10): O is the thread item on the gap's
/// older side (the root when the gap is the thread's oldest item) and N the reply on its newer side; when both are
/// placed in `main` with no gap item of `main` between them, every event of the span is stored, and the replies of the
/// thread placed in `main` between O and N and missing from the thread are the gap's content, in `main`'s order.
enum StoredThreadSpan {
    /// The replies, or `nil` when `main` does not hold the span.
    static func replies<T: RoomStateQuerying & ~Copyable>(of target: ThreadGapTarget, in store: borrowing T) throws(StoreFailure) -> [EventNid]? {
        let older: EventNid
        switch try store.query(ThreadNeighbourQuery.older, Parameters(target.rootNid, target.key)).first {
        case .none: older = target.rootNid
        case .some(let item):
            guard let event = item.event else {
                return nil
            }
            older = event
        }
        guard let newerItem = try store.query(ThreadNeighbourQuery.newer, Parameters(target.rootNid, target.key)).first, let newer = newerItem.event,
            case .interned(let room) = try store.lookup(target.room), let main = try store.query(MainSequenceIDQuery.ofRoom, room).first,
            let olderKey = try store.query(MainKeyOfEventQuery.of, Parameters(main, older)).first,
            let newerKey = try store.query(MainKeyOfEventQuery.of, Parameters(main, newer)).first, olderKey < newerKey,
            try store.query(MainGapBetweenQuery.any, Parameters(main, olderKey, newerKey)).isEmpty
        else {
            return nil
        }
        return try store.query(MainThreadRepliesQuery.between, Parameters(main, olderKey, newerKey, target.rootNid))
    }
}

/// A thread item next to a gap: an event or another gap.
private struct ThreadNeighbour: Sendable, SQLRowDecodable {
    /// The event, `nil` for a gap item.
    let event: EventNid?

    /// Decodes `event_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.optionalInt64(0).map { value throws(StoreFailure) in
            do {
                return try EventNid(value)
            } catch {
                throw row.failure(0, .outOfRange)
            }
        }
    }
}

/// The thread items on either side of a gap.
private enum ThreadNeighbourQuery: StoreQuery {
    /// The item right before the key.
    case older
    /// The item right after the key.
    case newer

    /// Root, key.
    typealias Bindings = Parameters<EventNid, OrderKey>
    /// The item.
    typealias Row = ThreadNeighbour

    /// The SQL; the primary key's root prefix bounds the search to one thread.
    var sql: StaticString {
        switch self {
        case .older: "SELECT event_nid FROM thread_item WHERE root_nid = ?1 AND order_key < ?2 ORDER BY order_key DESC LIMIT 1"
        case .newer: "SELECT event_nid FROM thread_item WHERE root_nid = ?1 AND order_key > ?2 ORDER BY order_key LIMIT 1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's main sequence.
private enum MainSequenceIDQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The sequence ID.
    typealias Row = Int64

    /// The SQL; the partial unique index answers it.
    var sql: StaticString { "SELECT sequence_id FROM timeline_sequence WHERE room_nid = ?1 AND role = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// An event's key in a sequence.
private enum MainKeyOfEventQuery: StoreQuery {
    /// By event.
    case of

    /// Sequence, event.
    typealias Bindings = Parameters<Int64, EventNid>
    /// The key.
    typealias Row = OrderKey

    /// The SQL; the unique event index answers it.
    var sql: StaticString { "SELECT order_key FROM timeline_item WHERE event_nid = ?2 AND sequence_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A gap item of a sequence between two keys.
private enum MainGapBetweenQuery: StoreQuery {
    /// Any.
    case any

    /// Sequence, lower key, upper key.
    typealias Bindings = Parameters<Int64, OrderKey, OrderKey>
    /// The gap's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT gap_id FROM timeline_item WHERE sequence_id = ?1 AND order_key > ?2 AND order_key < ?3 AND kind = 2 LIMIT 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The thread's replies placed in a sequence between two keys and not yet in the thread, in the sequence's order.
private enum MainThreadRepliesQuery: StoreQuery {
    /// Between the keys.
    case between

    /// Sequence, lower key, upper key, root.
    typealias Bindings = Parameters<Int64, OrderKey, OrderKey, EventNid>
    /// The reply.
    typealias Row = EventNid

    /// The SQL; a span is a bounded stretch of one room's sequence.
    var sql: StaticString {
        """
        SELECT ti.event_nid FROM timeline_item AS ti JOIN event_thread AS et ON et.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.order_key > ?2 AND ti.order_key < ?3 AND ti.kind = 1 AND et.thread = 2 AND et.root_nid = ?4
          AND NOT EXISTS (SELECT 1 FROM thread_item AS x WHERE x.event_nid = ti.event_nid)
        ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
