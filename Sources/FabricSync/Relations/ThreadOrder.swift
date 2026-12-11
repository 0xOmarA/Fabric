package import FabricCore
package import FabricStore

/// The per-thread persisted order (DC 8.5 "Thread order", "Live appends"; C89): `thread_item` rows with the
/// same `OrderKey` encoding as the room's sequences and `thread_gap` rows for unknown stretches.
///
/// The live end of each thread is appended in the transaction that merges a sync batch (DC 7.3 step 5):
/// the merge passes the batch's thread replies, oldest first. A thread whose last contiguous append
/// happened at the room's current live-gap counter continues without a gap; any other thread (a gap was
/// inserted at the room's live end since, or the thread is new to this store) first gets a thread gap from
/// the batch's `next_batch` back to its `continuous_through`, which `/relations` fills with sync tokens
/// (W5.2). A reply that already holds a slot keeps it for life.
///
/// A thread the store has no order of yet (its replies came only through `/threads`, `/messages` or a bundle) is
/// seeded when its view first opens (DC 8.5 "First open", `seed(root:room:in:)`): one open gap from the stored sync
/// position with no older side, and the thread state that makes the next live reply continue after it.
///
/// ```swift
/// try ThreadOrder.appendLive(replies, batch: ThreadLiveBatch(room: room, nextBatch: token, liveGapSequence: seq), in: &txn)
/// ```
package enum ThreadOrder {
    /// The majors a gap reserves before the events after it, so back-pagination into the gap counts down
    /// without fractions (DC 7.1).
    static let gapReservation: Int64 = 1 << 32

    /// Appends `replies`, oldest first, to the live end of their threads.
    package static func appendLive(_ replies: [ThreadLiveReply], batch: ThreadLiveBatch, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let room = try txn.intern(batch.room)
        var order: [EventNid] = []
        var byRoot: [EventNid: [ThreadAppend]] = [:]
        for reply in replies {
            guard case .interned(let event) = try txn.lookup(reply.event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "thread order: a reply is not stored"))
            }
            guard try txn.query(ThreadSlotQuery.rootOf, event.nid).isEmpty else {
                continue
            }
            let root = try txn.intern(reply.root, receivedIn: room).nid
            if byRoot[root] == nil {
                order.append(root)
            }
            byRoot[root, default: []].append(ThreadAppend(event: event.nid, id: reply.event, root: reply.root))
        }
        for root in order {
            try append(byRoot[root] ?? [], to: root, room: room, batch: batch, in: &txn)
        }
    }

    /// Seeds the order of the thread of `root` in `room` when the store holds none (DC 8.5 "First open"): one open gap
    /// whose newer side is the stored sync position and which has no older side, and the thread state recording that
    /// position and the room's live-gap counter, so the next live reply of an unchanged live end appends after the gap
    /// exactly as `appendLive` would. The check that the thread has neither state nor items runs in this transaction,
    /// so a live append that committed first wins and no second gap is ever placed beside its gap (DC 7.3).
    package static func seed(root: EventNid, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> ThreadSeed {
        guard try txn.query(ThreadStateQuery.ofRoot, root).isEmpty, try txn.query(ThreadLastItemQuery.ofRoot, root).isEmpty else {
            return .alreadyOrdered
        }
        guard case .stored(let position) = try txn.streamPosition(), case .streaming(let token) = position.phase,
            case .interned(let roomNid) = try txn.lookup(room), let capture = try MemberCapture.read(roomNid, in: txn),
            case .interned(let rootID) = try txn.identifier(of: root)
        else {
            return .notStreaming
        }
        let marks: Set<DirtyScope> = [.room(room), .thread(room, root: rootID)]
        guard let gap = try txn.query(ThreadGapInsert.insert, Parameters(root, token.rawValue, nil)).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "thread order: gap insert returned no row"))
        }
        try txn.execute(ThreadItemWrite.gap, Parameters(root, ThreadOrderKey(major: 1).bytes, gap), effect: .changes([.timeline: marks]))
        try txn.execute(ThreadStateWrite.upsert, Parameters(root, roomNid, token.rawValue, capture.liveGapSeq), effect: .changes([.timeline: marks]))
        do {
            return .seeded(try ThreadGapID(gap))
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "thread_gap.gap_id", defect: .outOfRange))
        }
    }

    /// Reopens the trailing span after a limited room sync, even when that sync contained no reply to the thread.
    /// Otherwise the existing gap remains the durable cursor for background history.
    static func prepareHistory(_ root: EventId, in room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> ThreadSeed {
        guard case .stored(let position) = try txn.streamPosition(), case .streaming(let token) = position.phase,
              case .interned(let roomNid) = try txn.lookup(room), case .interned(let reference) = try txn.lookup(root),
              reference.container == roomNid, let sequence = try txn.query(ThreadHistoryRoom.sequence, roomNid).first
        else { return .notStreaming }
        let nid = reference.nid
        if let state = try txn.query(ThreadStateQuery.ofRoot, nid).first {
            if state.roomGapSequence != sequence {
                let batch = ThreadLiveBatch(room: room, nextBatch: token, liveGapSequence: sequence)
                let marks: Set<DirtyScope> = [.room(room), .thread(room, root: root)]
                _ = try liveEnd(of: nid, batch: batch, marks: marks, in: &txn)
                try txn.execute(ThreadStateWrite.upsert, Parameters(nid, roomNid, token.rawValue, sequence), effect: .changes([.timeline: marks]))
            }
        } else {
            let result = try seed(root: nid, room: room, in: &txn)
            if case .seeded = result { return result }
            try txn.execute(ThreadStateWrite.upsert, Parameters(nid, roomNid, token.rawValue, sequence),
                            effect: .changes([.timeline: [.room(room), .thread(room, root: root)]]))
        }
        guard let gap = try txn.query(ThreadHistoryGap.newest, nid).first else { return .alreadyOrdered }
        do {
            return .seeded(try ThreadGapID(gap))
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "thread_gap.gap_id", defect: .outOfRange))
        }
    }

    /// Appends one thread's new replies, inserting a gap first unless the thread is contiguous.
    private static func append(
        _ appends: [ThreadAppend], to root: EventNid, room: RoomNid, batch: ThreadLiveBatch,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let first = appends.first else {
            return
        }
        let marks: Set<DirtyScope> = Set(appends.map { DirtyScope.event(batch.room, $0.id) }).union([
            .room(batch.room), .thread(batch.room, root: first.root),
        ])
        let start = try liveEnd(of: root, batch: batch, marks: marks, in: &txn)
        for (offset, append) in appends.enumerated() {
            try txn.execute(
                ThreadItemWrite.event,
                Parameters(root, ThreadOrderKey(major: try add(start, Int64(offset))).bytes, append.event.value),
                effect: .changes([.timeline: marks]))
        }
        try txn.execute(
            ThreadStateWrite.upsert, Parameters(root, room, batch.nextBatch.rawValue, batch.liveGapSequence),
            effect: .changes([.timeline: marks]))
    }

    /// Prepares the live end of the thread of `root` for the batch's replies and returns the major of the
    /// first one: right after the last item when the thread is contiguous with the room's live end,
    /// otherwise after a gap (the thread's trailing gap taking the batch as its newer side, or a new one).
    private static func liveEnd(
        of root: EventNid, batch: ThreadLiveBatch, marks: Set<DirtyScope>, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Int64 {
        let state = try txn.query(ThreadStateQuery.ofRoot, root).first
        let last = try txn.query(ThreadLastItemQuery.ofRoot, root).first
        let contiguous = state?.roomGapSequence == batch.liveGapSequence
        switch (contiguous, last) {
        case (true, .some(let last)):
            return try last.successor()
        case (false, .some(let last)) where last.kind == .gap:
            try txn.execute(
                ThreadGapWrite.takeNewerSide, Parameters(batch.nextBatch.rawValue, try last.gap()),
                effect: .changes([.timeline: marks]))
            return try last.successor()
        case (true, .none), (false, _):
            let base = last?.key.major ?? 0
            let gap = try insertGap(root: root, batch: batch, olderSide: state?.continuousThrough, in: txn)
            try txn.execute(
                ThreadItemWrite.gap, Parameters(root, ThreadOrderKey(major: try add(base, 1)).bytes, gap),
                effect: .changes([.timeline: marks]))
            return try add(base, gapReservation)
        }
    }

    /// Inserts a thread gap whose newer side is the batch's `next_batch` and whose older side is the
    /// thread's last contiguous position, when known.
    private static func insertGap(
        root: EventNid, batch: ThreadLiveBatch, olderSide: String?, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Int64 {
        guard let gap = try txn.query(ThreadGapInsert.insert, Parameters(root, batch.nextBatch.rawValue, olderSide)).first
        else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "thread order: gap insert returned no row"))
        }
        return gap
    }

    /// `lhs + rhs`, refusing a major beyond the 64-bit range instead of trapping.
    static func add(_ lhs: Int64, _ rhs: Int64) throws(StoreFailure) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "thread order: order key major overflow"))
        }
        return sum
    }
}

private enum ThreadHistoryRoom: StoreQuery {
    case sequence

    typealias Bindings = RoomNid
    typealias Row = Int64

    var module: SchemaModuleID { .sync }

    var sql: StaticString {
        "SELECT live_gap_seq FROM room_meta WHERE room_nid = ?1 AND own_membership = 1"
    }
}

private enum ThreadHistoryGap: StoreQuery {
    case newest

    typealias Bindings = EventNid
    typealias Row = Int64

    var module: SchemaModuleID { .sync }

    var sql: StaticString {
        """
        SELECT i.gap_id FROM thread_item AS i JOIN thread_gap AS g ON g.gap_id = i.gap_id
        WHERE i.root_nid = ?1 ORDER BY i.order_key DESC LIMIT 1
        """
    }
}

/// What seeding a thread's order did (DC 8.5 "First open").
package enum ThreadSeed: Sendable, Equatable {
    /// The order was seeded with this open gap, which a fill asks `/relations` for.
    case seeded(ThreadGapID)
    /// The thread already has an order (a live reply placed it first); its own gap rows are what views fill.
    case alreadyOrdered
    /// The store has no sync position (the first sync has not finished) or no record of the room: nothing to seed from.
    case notStreaming
}

/// One thread reply of a sync batch, as the merge hands it over.
package struct ThreadLiveReply: Sendable, Equatable {
    /// The reply, already stored.
    package let event: EventId
    /// The root its `m.thread` relation names, stored or not.
    package let root: EventId

    /// A reply of the thread of `root`.
    package init(event: EventId, root: EventId) {
        self.event = event
        self.root = root
    }
}

/// The batch a live append belongs to.
package struct ThreadLiveBatch: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The batch's `next_batch`: the newer side of a gap inserted before its replies, and the thread's new
    /// `continuous_through`.
    package let nextBatch: SyncToken
    /// `room_meta.live_gap_seq` after the merge placed the batch.
    package let liveGapSequence: Int64

    /// A batch of `room`.
    package init(room: RoomId, nextBatch: SyncToken, liveGapSequence: Int64) {
        self.room = room
        self.nextBatch = nextBatch
        self.liveGapSequence = liveGapSequence
    }
}

/// One reply to append, with the IDs its marks need.
private struct ThreadAppend {
    /// The reply's integer.
    let event: EventNid
    /// The reply's ID.
    let id: EventId
    /// The root's ID.
    let root: EventId
}

/// An `OrderKey` with an empty fraction, the only form live appends write (DC 7.1: 8 bytes big-endian of
/// `major` with the sign bit flipped, then the `minor` bytes, here none).
struct ThreadOrderKey: Sendable, Equatable {
    /// The integer part.
    let major: Int64

    /// A key at `major`.
    init(major: Int64) {
        self.major = major
    }

    /// The integer part of stored key bytes; a key shorter than 8 bytes is `corruptRow`.
    init(stored bytes: [UInt8]) throws(StoreFailure) {
        guard bytes.count >= 8 else {
            throw .corruptRow(RowLocation(module: .sync, column: "thread_item.order_key", defect: .outOfRange))
        }
        let flipped = bytes.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        major = Int64(bitPattern: flipped ^ (1 << 63))
    }

    /// The stored bytes.
    var bytes: [UInt8] {
        let flipped = UInt64(bitPattern: major) ^ (1 << 63)
        return (0..<8).reversed().map { UInt8(truncatingIfNeeded: flipped >> (UInt64($0) * 8)) }
    }
}

/// The last item of a thread.
private struct ThreadLastItem: Sendable, SQLRowDecodable {
    /// Its key.
    let key: ThreadOrderKey
    /// Event or gap.
    let kind: ItemKind
    /// Its gap, present iff a gap.
    let gapID: Int64?

    /// Decodes `order_key, kind, gap_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try ThreadOrderKey(stored: try row.blob(0))
        kind = try row.code(ItemKind.self, 1)
        gapID = try row.optionalInt64(2)
    }

    /// The major of the next item: one more after an event, a whole reservation after a gap.
    func successor() throws(StoreFailure) -> Int64 {
        try ThreadOrder.add(key.major, kind == .gap ? ThreadOrder.gapReservation : 1)
    }

    /// The gap's ID; a gap item without one is `corruptRow`.
    func gap() throws(StoreFailure) -> Int64 {
        guard let gapID else {
            throw .corruptRow(RowLocation(module: .sync, column: "thread_item.gap_id", defect: .missingColumn))
        }
        return gapID
    }
}

/// A thread's `thread_state` row.
private struct ThreadState: Sendable, SQLRowDecodable {
    /// `continuous_through`.
    let continuousThrough: String
    /// `room_gap_seq`.
    let roomGapSequence: Int64

    /// Decodes `continuous_through, room_gap_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        continuousThrough = try row.text(0)
        roomGapSequence = try row.int64(1)
    }
}

/// A thread's continuity state (hot: per thread of a batch).
private enum ThreadStateQuery: StoreQuery {
    /// The row.
    case ofRoot

    /// The root.
    typealias Bindings = EventNid
    /// The state.
    typealias Row = ThreadState

    /// The SQL.
    var sql: StaticString { "SELECT continuous_through, room_gap_seq FROM thread_state WHERE root_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread of a batch.
    var heat: StatementHeat { .hot }
}

/// A thread's last item (hot).
private enum ThreadLastItemQuery: StoreQuery {
    /// The item with the greatest key.
    case ofRoot

    /// The root.
    typealias Bindings = EventNid
    /// The item.
    typealias Row = ThreadLastItem

    /// The SQL.
    var sql: StaticString {
        "SELECT order_key, kind, gap_id FROM thread_item WHERE root_nid = ? ORDER BY order_key DESC LIMIT 1"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread of a batch.
    var heat: StatementHeat { .hot }
}

/// Inserts a thread gap and returns its ID (hot).
private enum ThreadGapInsert: StoreQuery {
    /// The insert.
    case insert

    /// root, newer-side token, older-side token.
    typealias Bindings = Parameters<EventNid, String, String?>
    /// The new gap's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO thread_gap (root_nid, from_token, to_token, fill, attempts) VALUES (?, ?, ?, 1, 0) RETURNING gap_id"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread that needs a gap.
    var heat: StatementHeat { .hot }
}

/// Moves an existing trailing gap's newer side to a new batch instead of creating a gap beside it (DC 7.3:
/// gaps never sit next to each other and a surviving gap keeps its ID; hot).
private enum ThreadGapWrite: StoreStatement {
    /// The update.
    case takeNewerSide

    /// newer-side token, gap.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE thread_gap SET from_token = ? WHERE gap_id = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread that needs a gap.
    var heat: StatementHeat { .hot }
}

/// Inserts a thread item (hot).
private enum ThreadItemWrite: StoreStatement {
    /// An event item.
    case event
    /// A gap item.
    case gap

    /// root, key, event or gap.
    typealias Bindings = Parameters<EventNid, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .event: "INSERT INTO thread_item (root_nid, order_key, kind, event_nid, gap_id) VALUES (?, ?, 1, ?, NULL)"
        case .gap: "INSERT INTO thread_item (root_nid, order_key, kind, event_nid, gap_id) VALUES (?, ?, 2, NULL, ?)"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per reply.
    var heat: StatementHeat { .hot }
}

/// Writes a thread's continuity state (hot).
private enum ThreadStateWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// root, room, `continuous_through`, `room_gap_seq`.
    typealias Bindings = Parameters<EventNid, RoomNid, String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO thread_state (root_nid, room_nid, continuous_through, room_gap_seq) VALUES (?, ?, ?, ?)
        ON CONFLICT (root_nid) DO UPDATE SET
          continuous_through = excluded.continuous_through, room_gap_seq = excluded.room_gap_seq
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per thread of a batch.
    var heat: StatementHeat { .hot }
}
