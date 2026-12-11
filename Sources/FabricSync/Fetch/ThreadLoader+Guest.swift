internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

// Thread fills prefer an order the local room timeline already proves. Guests use `/messages` for the
// remaining gaps because they cannot use `/relations`.

extension ThreadLoader {
    /// Seeds and fills one bounded local page per root in a single transaction. Unproven gaps keep their server cursor.
    func reconcileStoredHistory(_ work: [ThreadHistoryWork], trace: TraceID) async throws(StoreFailure) {
        await writer.urgency.yield()
        let now = time.continuousNow
        _ = try await writer.write(.pagination(trace, .searchBackfill), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            for thread in work {
                guard case .seeded(let gap) = try ThreadOrder.prepareHistory(thread.root, in: thread.room, in: &txn),
                      let target = try ThreadGapTarget.read(gap, in: txn),
                      let replies = try StoredThreadSpan.replies(of: target, pageSize: StoredThreadSpan.backgroundPageSize, in: txn) else { continue }
                _ = try Self.placeStoredRows(replies, into: target, limit: StoredThreadSpan.backgroundPageSize, in: &txn)
            }
        }
    }

    /// Tries the room's stored history before requesting any thread history, for members and guests alike.
    func fillFromLocalHistory(_ gap: ThreadGapID, trace: TraceID, background: Bool) async throws(ThreadFillFailure) -> ThreadFill? {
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
        guard span != nil else { return nil }
        return try await closeFromStoredRows(target, trace: trace, background: background)
    }

    /// Closes `target` with the stored replies `main` holds between its sides, read again in the transaction.
    private func closeFromStoredRows(_ target: ThreadGapTarget, trace: TraceID, background: Bool) async throws(ThreadFillFailure) -> ThreadFill {
        let now = time.continuousNow
        do {
            if background { await writer.urgency.yield() }
            return try await writer.write(.pagination(trace, background ? .searchBackfill : .visibleGap(target.room)),
                                          context: CommitContext(attention: .none, now: now, receivedAt: now)) {
                txn throws(StoreFailure) in
                guard let current = try ThreadGapTarget.read(target.gap, in: txn), current.from == target.from, current.to == target.to else {
                    return .discardedStale
                }
                guard let replies = try StoredThreadSpan.replies(of: current, in: txn) else {
                    return .discardedStale
                }
                return try Self.placeStoredRows(replies, into: current, limit: StoredThreadSpan.pageSize, in: &txn)
            }.value
        } catch {
            throw .store(error)
        }
    }

    private static func placeStoredRows(_ replies: [EventNid], into target: ThreadGapTarget, limit: Int, in txn: inout WriteTransaction)
        throws(StoreFailure) -> ThreadFill
    {
        let marks = ThreadPlacement.fillMarks(of: target)
        let page = Array(replies.suffix(limit))
        try ThreadPlacement.insert(page, before: target, marks: marks, in: &txn)
        if replies.count > page.count { return .continuedFromStoredRows(replies: page.count) }
        try ThreadPlacement.close(target, marks: marks, in: &txn)
        return .closedFromStoredRows(replies: page.count)
    }

    /// Asks one `/messages` page of the gap's span and places its replies of the thread.
    func fillThroughRoomMessages(_ gap: ThreadGapID, trace: TraceID, background: Bool) async throws(ThreadFillFailure) -> ThreadFill {
        let target: ThreadGapTarget
        do {
            guard let read = try await readers.read({ snapshot throws(StoreFailure) in try ThreadGapTarget.read(gap, in: snapshot) }).value
            else { return .gapGone }
            target = read
        } catch {
            throw .store(error)
        }
        let received: Received<GetRoomEventsResponse>
        do {
            received = try await sender.read(
                GetRoomEvents(roomId: target.room, dir: .b, from: target.from, to: target.to, limit: Self.messagesPageSize, filter: Self.lazyMembers),
                scope: scope, options: ReadOptions(base: SendOptions(priority: background ? .maintenance : .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let replies = received.value.chunk.filter { Self.relates($0, toThreadOf: target.root) }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        do {
            if background { await writer.urgency.yield() }
            return try await writer.write(.pagination(trace, background ? .searchBackfill : .visibleGap(target.room)), context: context) { txn throws(StoreFailure) in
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

/// Proves a thread span from its neighbours in the stored room order, using the root and live end as outer anchors.
/// Returns the newest page in main order, with one look-ahead reply when there is another page.
enum StoredThreadSpan {
    static let pageSize = 50
    static let backgroundPageSize = 160

    /// The replies, or `nil` when `main` does not hold the span.
    static func replies<T: RoomStateQuerying & ~Copyable>(of target: ThreadGapTarget, pageSize: Int = Self.pageSize, in store: borrowing T)
        throws(StoreFailure) -> [EventNid]?
    {
        let older: EventNid
        switch try store.query(ThreadNeighbourQuery.older, Parameters(target.rootNid, target.key)).first {
        case .none: older = target.rootNid
        case .some(let item):
            guard let event = item.event else {
                return nil
            }
            older = event
        }
        guard case .interned(let room) = try store.lookup(target.room), let main = try store.query(MainSequenceIDQuery.ofRoom, room).first,
              let liveState = try store.query(KnownThreadQuery.roomState, Parameters(target.rootNid, room)).first,
              let olderKey = try store.query(MainKeyOfEventQuery.of, Parameters(main, older)).first,
              try store.query(ThreadMissingFromMainQuery.any, Parameters(target.rootNid, main)).isEmpty
        else {
            return nil
        }
        let newerKey: OrderKey?
        if let newerItem = try store.query(ThreadNeighbourQuery.newer, Parameters(target.rootNid, target.key)).first {
            guard let newer = newerItem.event, let key = try store.query(MainKeyOfEventQuery.of, Parameters(main, newer)).first,
                  olderKey < key else { return nil }
            newerKey = key
        } else {
            // No reply is ordered above the gap. A contiguous main timeline through its live end is the newer anchor.
            guard liveState == 2 else { return nil }
            newerKey = nil
        }
        guard try store.query(MainGapBetweenQuery.any, Parameters(main, olderKey, newerKey)).isEmpty else { return nil }
        return try store.query(MainThreadRepliesQuery.between, Parameters(main, olderKey, newerKey, target.rootNid, Int64(pageSize + 1))).reversed()
    }
}

private enum KnownThreadQuery: StoreQuery {
    case roomState

    typealias Bindings = Parameters<EventNid, RoomNid>
    typealias Row = Int64

    var module: SchemaModuleID { .sync }
    var sql: StaticString {
        """
        SELECT m.live_state FROM thread_summary AS s
        JOIN room_meta AS m ON m.room_nid = s.room_nid
        WHERE s.root_nid = ?1 AND m.room_nid = ?2
        """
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
    typealias Bindings = Parameters<Int64, OrderKey, OrderKey?>
    /// The gap's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT g.gap_id FROM timeline_gap AS g CROSS JOIN timeline_item AS i ON i.gap_id = g.gap_id
        WHERE g.sequence_id = ?1 AND i.sequence_id = ?1 AND i.order_key > ?2 AND (?3 IS NULL OR i.order_key < ?3)
        LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The thread's replies placed in a sequence between two keys and not yet in the thread, in the sequence's order.
private enum MainThreadRepliesQuery: StoreQuery {
    /// Between the keys.
    case between

    /// Sequence, lower key, upper key, root.
    typealias Bindings = Parameters<Int64, OrderKey, OrderKey?, EventNid, Int64>
    /// The reply.
    typealias Row = EventNid

    /// The SQL; a span is a bounded stretch of one room's sequence.
    var sql: StaticString {
        """
        SELECT i.event_nid FROM event_thread AS et CROSS JOIN timeline_item AS i ON i.event_nid = et.event_nid
        WHERE et.root_nid = ?4 AND et.thread = 2 AND i.sequence_id = ?1 AND i.order_key > ?2 AND (?3 IS NULL OR i.order_key < ?3)
          AND NOT EXISTS (SELECT 1 FROM thread_item AS x WHERE x.event_nid = i.event_nid)
        ORDER BY i.order_key DESC LIMIT ?5
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A bundle can advertise replies the room history didn't return. An unplaced local reply also prevents the room
/// timeline from proving the thread's order. Consult the server in either case.
private enum ThreadMissingFromMainQuery: StoreQuery {
    case any

    typealias Bindings = Parameters<EventNid, Int64>
    typealias Row = Int64

    var module: SchemaModuleID { .sync }

    var sql: StaticString {
        """
        SELECT 1 FROM thread_summary WHERE root_nid = ?1 AND server_count > reply_count
        UNION ALL
        SELECT 1 FROM event_thread AS t WHERE t.root_nid = ?1 AND t.thread = 2
          AND NOT EXISTS (SELECT 1 FROM thread_item AS x WHERE x.event_nid = t.event_nid)
          AND NOT EXISTS (SELECT 1 FROM timeline_item AS i WHERE i.event_nid = t.event_nid AND i.sequence_id = ?2)
        LIMIT 1
        """
    }
}
