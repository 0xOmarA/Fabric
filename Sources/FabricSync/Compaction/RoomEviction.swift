internal import FabricCore
internal import FabricStore

/// One eviction chunk in one room (DC 16 "Events of unencrypted rooms", "Events of encrypted rooms", "Notification
/// horizon"): whole pages from the oldest end of the room's main sequence, replaced by a gap of cause `eviction` whose
/// backward token is the boundary token recorded on the first kept item.
///
/// A page can only leave if a later page can bring it back, so a range always ends right before an item that holds a
/// `timeline_page_boundary` token: that token paginates exactly the range again. The walk goes oldest first over the
/// main sequence and gathers consecutive pages into one range up to the policy's events per chunk (a single page is
/// never split, however large). A range never reaches:
///
/// - the newest `keptNewestEvents` events of the room;
/// - past the user's read position (the receipt and join terms of `ScopeWalk`, a lower bound of DC 11.3's position),
///   so unread counts never change;
/// - an undecryptable event (EI's participant holds it in place: no session is held, so a later page could not
///   decrypt it), or an event of a thread, whose order and counts live outside the main sequence;
/// - a gap or boundary in its middle: a range is a run of events.
///
/// The participants may refuse a range (PN refuses one beside a gap with open notification gap work, PN 1.7.3); the
/// walk then starts again after it. What the range held: its items and page boundaries go, its events go through
/// `EventPurge`, the room's notification horizon moves to the first kept item (PN's participant), and the gap takes
/// its place, or an older gap right before it takes the range's token and keeps its ID (DC 7.3: gaps never sit next
/// to each other). A room-start or visibility boundary that opened the sequence goes too, so the search coverage of
/// the room reads `gapsRemain` from its top item.
struct RoomEviction {
    /// The room.
    let room: EvictionRoom
    /// The account, whose receipts and join bound the evictable range.
    let account: UserId
    /// The rules.
    let policy: CompactionPolicy
    /// The targets whose rows follow.
    let participants: [any EvictionParticipant]

    /// The most items one walk reads.
    private var walkLimit: Int {
        policy.eventsPerChunk.multipliedReportingOverflow(by: 4).partialValue + 64
    }

    /// Evicts the oldest admissible range of the room, if it has one.
    func run(in txn: inout WriteTransaction) throws(StoreFailure) -> RoomEvictionOutcome {
        guard let main = try txn.query(MainSequenceQuery.ofRoom, room.nid).first?.sequence,
            let limit = try evictableLimit(main: main, in: txn)
        else {
            return .nothingEvictable
        }
        let items = try txn.query(EvictionWalkQuery.fromStart, Parameters(main, Int64(walkLimit)))
        let held = try heldInPlace(items, in: txn)
        var start = 0
        var older: EvictionWalkItem?
        while let range = Self.select(items, from: start, after: older, limit: limit, held: held, cap: policy.eventsPerChunk) {
            let candidate = EvictionCandidate(room: room.id, roomNid: room.nid, olderNeighbour: range.older?.gap.map(EvictionNeighbour.gap) ?? .noGap)
            if try admitted(candidate, in: txn) {
                return .evicted(try evict(range, items: items, in: main, &txn))
            }
            start = range.end
            older = items[range.end - 1]
        }
        return .nothingEvictable
    }

    /// The newest key a range may reach: the older of the `keptNewestEvents`-th newest event and the read position's
    /// lower bound; absent when the room is shorter than what it keeps, or nothing is known read.
    private func evictableLimit(main: SequenceID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OrderKey? {
        guard let kept = try txn.query(KeptEventsBoundaryQuery.oldestKept, Parameters(main, Int64(policy.keptNewestEvents - 1))).first else {
            return nil
        }
        let walk = try ScopeWalk.prepare(room: room.nid, account: account, in: txn)
        guard let read = walk.bound(for: .main)?.key else {
            return nil
        }
        return min(kept, read)
    }

    /// The events no range may hold: thread events, and those a participant holds (undecryptable ones).
    private func heldInPlace(_ items: [EvictionWalkItem], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        let events = items.compactMap(\.event)
        var held = Set<EventNid>()
        for event in events where !(try txn.query(ThreadInvolvementQuery.byEvent, event)).isEmpty {
            held.insert(event)
        }
        for participant in participants {
            held.formUnion(try participant.heldInPlace(among: events, room: room.nid, in: txn))
        }
        return held
    }

    /// Whether every participant admits the range.
    private func admitted(_ candidate: EvictionCandidate, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        for participant in participants where !(try participant.admits(candidate, in: txn)) {
            return false
        }
        return true
    }

    /// Removes `range` and puts its gap in place.
    private func evict(_ range: SelectedRange, items: [EvictionWalkItem], in main: SequenceID, _ txn: inout WriteTransaction)
        throws(StoreFailure) -> EvictedSummary
    {
        let slots = TimelineSlots(room: room.id, roomNid: room.nid)
        let evicted = Array(items[range.start..<range.end])
        let kept = items[range.end]
        guard let token = kept.token, let newest = evicted.last else {
            throw TimelineSlots.invariant("an eviction range without its boundary token")
        }
        for item in evicted {
            try slots.deleteItem(at: item.key, in: main, &txn)
        }
        try txn.execute(PageBoundaryDelete.range, Parameters(main, evicted[0].key, kept.key), effect: .bookkeeping)
        if let older = range.older, older.kind == .boundary, range.olderIsFirst {
            try slots.deleteItem(at: older.key, in: main, &txn)
        }
        if let gap = range.older?.gap {
            let record = try slots.gap(gap, txn)
            try slots.update(record.rewritten(tokens: GapTokens(backward: token, forward: record.tokens.forward), cause: .eviction), &txn)
        } else {
            let gap = try slots.insertGap(in: main, tokens: GapTokens(backward: token, forward: nil), cause: .eviction, &txn)
            try slots.insert(SlotItem(sequence: main, order: newest.key, content: .gap(gap)), event: nil, &txn)
        }
        let span = EvictedRange(room: room.id, roomNid: room.nid, keptFrom: kept.key, newestEvicted: newest.key)
        for participant in participants {
            try participant.rangeEvicted(span, in: &txn)
        }
        let purge = EventPurge(room: room.id, roomNid: room.nid, cause: .eviction, participants: participants)
        let report = try purge.delete(evicted.compactMap(\.event), in: &txn)
        return EvictedSummary(events: evicted.count, deleted: report.deleted.count, released: report.releasedIntegers)
    }

    /// The oldest range in `items` from `start` on (DC 16), gathering consecutive pages up to `cap` events.
    ///
    /// A range is a run of events that ends right before an event with a boundary token; it starts after the last
    /// gap, boundary or held event before it, or at the boundary event that ended the previous candidate. Every key in
    /// it is at most `limit`.
    static func select(
        _ items: [EvictionWalkItem], from start: Int, after older: EvictionWalkItem?, limit: OrderKey, held: Set<EventNid>, cap: Int
    ) -> SelectedRange? {
        var best: SelectedRange?
        var segment: Int?
        var neighbour = older
        var neighbourIndex = start - 1
        var index = start
        while index < items.count, items[index].key <= limit {
            let item = items[index]
            guard let event = item.event, !held.contains(event) else {
                if best != nil {
                    break
                }
                segment = nil
                neighbour = item
                neighbourIndex = index
                index += 1
                continue
            }
            if item.token != nil, let first = segment, index > first {
                best = SelectedRange(start: first, end: index, older: neighbour, olderIsFirst: neighbourIndex == 0)
                if index - first >= cap {
                    break
                }
            }
            if segment == nil {
                segment = index
            }
            index += 1
        }
        return best
    }
}

/// The room one eviction chunk works in.
struct EvictionRoom: Sendable, Equatable {
    /// The room.
    let id: RoomId
    /// Its integer.
    let nid: RoomNid
}

/// What one eviction chunk did in a room.
enum RoomEvictionOutcome: Sendable, Equatable {
    /// A range left the room.
    case evicted(EvictedSummary)
    /// Nothing more of the room can go in this run.
    case nothingEvictable
}

/// The size of one evicted range.
struct EvictedSummary: Sendable, Equatable {
    /// Events that left the timeline.
    let events: Int
    /// Of those, events whose rows were deleted (the rest are pinned).
    let deleted: Int
    /// `event_ref` rows deleted.
    let released: Int
}

/// A range found by the walk: indexes into the walked items.
struct SelectedRange: Sendable, Equatable {
    /// The index of the range's oldest event.
    let start: Int
    /// The index of the kept event whose boundary token paginates the range again.
    let end: Int
    /// The item right before the range, when there is one.
    let older: EvictionWalkItem?
    /// Whether that item opens the sequence.
    let olderIsFirst: Bool
}

/// One item of the walk, with the boundary token recorded on it.
struct EvictionWalkItem: Sendable, Equatable, SQLRowDecodable {
    /// The key.
    let key: OrderKey
    /// What the slot holds.
    let kind: ItemKind
    /// The event, for event items.
    let event: EventNid?
    /// The gap, for gap items.
    let gap: GapID?
    /// The `end` token of the page whose oldest item this is, when one was recorded.
    let token: PaginationToken?

    /// An item from its parts.
    init(key: OrderKey, kind: ItemKind, event: EventNid?, gap: GapID?, token: PaginationToken?) {
        self.key = key
        self.kind = kind
        self.event = event
        self.gap = gap
        self.token = token
    }

    /// Decodes `order_key, kind, event_nid, gap_id, token`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.orderKey(0)
        kind = try row.code(ItemKind.self, 1)
        event = try row.optionalInt64(2) == nil ? nil : row.eventNid(2)
        gap = try row.optionalInt64(3) == nil ? nil : row.gapID(3)
        switch try row.optionalText(4) {
        case .some(let text):
            do {
                token = try PaginationToken(text)
            } catch {
                throw row.failure(4, .outOfRange)
            }
        case .none:
            token = nil
        }
    }
}

/// Walks a main sequence from its oldest item, with each item's boundary token.
enum EvictionWalkQuery: StoreQuery {
    /// From the start.
    case fromStart

    /// The sequence and the most items.
    typealias Bindings = Parameters<SequenceID, Int64>
    /// One item.
    typealias Row = EvictionWalkItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.order_key, i.kind, i.event_nid, i.gap_id, b.token
        FROM timeline_item AS i
        LEFT JOIN timeline_page_boundary AS b ON b.sequence_id = i.sequence_id AND b.order_key = i.order_key
        WHERE i.sequence_id = ?1 ORDER BY i.order_key LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The key of the oldest event among the room's newest kept events.
enum KeptEventsBoundaryQuery: StoreQuery {
    /// The `n`-th newest event item of a sequence (offset `n - 1`).
    case oldestKept

    /// The sequence and the offset.
    typealias Bindings = Parameters<SequenceID, Int64>
    /// The key.
    typealias Row = OrderKey

    /// The SQL.
    var sql: StaticString {
        "SELECT order_key FROM timeline_item WHERE sequence_id = ?1 AND kind = 1 ORDER BY order_key DESC LIMIT 1 OFFSET ?2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether an event belongs to a thread: a reply in one, or a root with a summary.
enum ThreadInvolvementQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT 1 FROM event_thread WHERE event_nid = ?1 AND thread = 2
        UNION ALL SELECT 1 FROM thread_summary WHERE root_nid = ?1 LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes the page boundaries of an evicted range.
enum PageBoundaryDelete: StoreStatement {
    /// From the range's oldest key up to the kept item's key, exclusive.
    case range

    /// The sequence and the two keys.
    typealias Bindings = Parameters<SequenceID, OrderKey, OrderKey>

    /// The SQL.
    var sql: StaticString {
        "DELETE FROM timeline_page_boundary WHERE sequence_id = ?1 AND order_key >= ?2 AND order_key < ?3"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
