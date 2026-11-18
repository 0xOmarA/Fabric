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
/// - while the store is within the policy's allowance past its budget, an event a participant waits for (a message
///   the search file does not hold yet); past it, such events go like any other;
/// - a gap or boundary in its middle: a range is a run of events.
///
/// Eviction always makes progress (DC 16, bounded growth): held items stay, but they never stop the walk. One chunk
/// reads a bounded window of the sequence (`walkLimit` items, more only while a single page fills the whole window);
/// when the window holds no admissible range, the chunk ends with a cursor at the last item no range may start with,
/// and the run's next chunk in this room reads on from there. After an eviction the cursor stays right before the
/// range, so the next range starts after the held items that ended this one, however many of them the oldest end
/// holds. The cursor lives in the run's memory only: a new run starts again at the oldest end.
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
    /// Whether the participants' waits keep their events (the store is within the policy's allowance past its budget).
    let honoursWaits: Bool

    /// The most items one window of the walk reads, unless a single page fills it.
    private var walkLimit: Int {
        policy.eventsPerChunk.multipliedReportingOverflow(by: 4).partialValue.addingReportingOverflow(64).partialValue
    }

    /// Evicts the oldest admissible range of the room at or after `cursor` (from the oldest end when absent), if the
    /// chunk's window holds one; else says where the next chunk reads on, or that nothing more can go in this run.
    func run(resuming cursor: EvictionCursor?, in txn: inout WriteTransaction) throws(StoreFailure) -> RoomEvictionOutcome {
        guard let main = try txn.query(MainSequenceQuery.ofRoom, room.nid).first?.sequence,
            let limit = try evictableLimit(main: main, in: txn)
        else {
            return .nothingEvictable
        }
        var requested = walkLimit
        while true {
            let window = try EvictionWindow.read(main, from: cursor, items: requested, in: txn)
            let held = try heldInPlace(window.items, in: txn)
            var walk = Self.select(window, from: window.firstCandidate, after: window.neighbour, limit: limit, held: held, cap: policy.eventsPerChunk)
            while case .range(let range) = walk {
                let candidate = EvictionCandidate(
                    room: room.id, roomNid: room.nid, olderNeighbour: range.older?.gap.map(EvictionNeighbour.gap) ?? .noGap)
                if try admitted(candidate, in: txn) {
                    let summary = try evict(range, items: window.items, in: main, &txn)
                    return .evicted(summary, resumeAt: range.older.map { EvictionCursor(neighbour: $0.key) })
                }
                walk = Self.select(
                    window, from: range.end, after: window.items[range.end - 1], limit: limit, held: held, cap: policy.eventsPerChunk)
            }
            switch walk {
            case .range, .exhausted:
                return .nothingEvictable
            case .windowEnded(let neighbourIndex):
                return .walked(resumeAt: EvictionCursor(neighbour: window.items[neighbourIndex].key))
            case .windowFilled:
                let (doubled, overflow) = requested.multipliedReportingOverflow(by: 2)
                guard !overflow else {
                    return .nothingEvictable
                }
                requested = doubled
            }
        }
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
            if honoursWaits {
                held.formUnion(try participant.waitsInPlace(among: events, room: room.nid, in: txn))
            }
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

    /// The oldest range in `window` from `start` on (DC 16), gathering consecutive pages up to `cap` events; or that
    /// none can come (the limit or the sequence's end was reached), or that the window ended first: with the index of
    /// the item right before the run of events still open there (the walk's next window reads on from it), or, when
    /// that run opened at the window's first candidate, that only a wider window can make progress.
    ///
    /// A range is a run of events that ends right before an item with a boundary token, which may be a held event
    /// (it stays, and its token still paginates the range again); it starts after the last gap, boundary or held event
    /// before it, or at the boundary event that ended the previous candidate. Every key in it is at most `limit`.
    static func select(
        _ window: EvictionWindow, from start: Int, after older: EvictionWalkItem?, limit: OrderKey, held: Set<EventNid>, cap: Int
    ) -> WindowWalk {
        let items = window.items
        var best: SelectedRange?
        var segment: Int?
        var neighbour = older
        var neighbourIndex: Int? = start > 0 ? start - 1 : nil
        var index = start
        while index < items.count {
            let item = items[index]
            guard item.key <= limit else {
                return best.map(WindowWalk.range) ?? .exhausted
            }
            guard let event = item.event, !held.contains(event) else {
                if item.token != nil, let first = segment, index > first {
                    return .range(
                        SelectedRange(start: first, end: index, older: neighbour, olderIsFirst: window.isFirstItem(neighbourIndex)))
                }
                if let best {
                    return .range(best)
                }
                segment = nil
                neighbour = item
                neighbourIndex = index
                index += 1
                continue
            }
            if item.token != nil, let first = segment, index > first {
                let range = SelectedRange(start: first, end: index, older: neighbour, olderIsFirst: window.isFirstItem(neighbourIndex))
                best = range
                if index - first >= cap {
                    return .range(range)
                }
            }
            if segment == nil {
                segment = index
            }
            index += 1
        }
        if let best {
            return .range(best)
        }
        if window.reachesEnd {
            return .exhausted
        }
        guard let neighbourIndex, neighbourIndex >= window.firstCandidate else {
            return .windowFilled
        }
        return .windowEnded(neighbourIndex: neighbourIndex)
    }
}

/// Where a room's walk reads on in the next chunk of the same compaction run: the key of an item no range starts
/// with (a gap, a boundary, a held event, or the last event of a refused range), which the next window reads first
/// as the neighbour of whatever follows it.
struct EvictionCursor: Sendable, Equatable {
    /// The neighbour's key.
    let neighbour: OrderKey
}

/// One bounded read of a main sequence for the walk.
struct EvictionWindow: Sendable, Equatable {
    /// The items, oldest first; when the walk resumes at a cursor, the first is the cursor's neighbour.
    let items: [EvictionWalkItem]
    /// The index of the first item a range may start with: 0 from the oldest end, 1 after a cursor's neighbour.
    let firstCandidate: Int
    /// The index of the sequence's first item, when the window holds it.
    let firstItem: Int?
    /// Whether the window reaches the sequence's newest item.
    let reachesEnd: Bool

    /// The item before the first candidate, when there is one.
    var neighbour: EvictionWalkItem? {
        firstCandidate > 0 ? items.first : nil
    }

    /// Whether the item at `index` (absent: none, before the window's oldest item) is the sequence's first item, so a
    /// boundary there that opened the sequence goes with the range after it.
    func isFirstItem(_ index: Int?) -> Bool {
        guard let index, let firstItem else {
            return false
        }
        return index == firstItem
    }

    /// Reads up to `count` items of `main` from the oldest end, or from `cursor`'s item on.
    static func read(_ main: SequenceID, from cursor: EvictionCursor?, items count: Int, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> EvictionWindow
    {
        guard let cursor else {
            let items = try txn.query(EvictionWalkQuery.fromStart, Parameters(main, Int64(count)))
            return EvictionWindow(items: items, firstCandidate: 0, firstItem: 0, reachesEnd: items.count < count)
        }
        let items = try txn.query(EvictionResumeQuery.fromKey, Parameters(main, cursor.neighbour, Int64(count)))
        let opensSequence = try txn.query(EarlierItemQuery.before, Parameters(main, cursor.neighbour)).isEmpty
        return EvictionWindow(items: items, firstCandidate: 1, firstItem: opensSequence ? 0 : nil, reachesEnd: items.count < count)
    }
}

/// How the walk of one window ended.
enum WindowWalk: Sendable, Equatable {
    /// The oldest range it found.
    case range(SelectedRange)
    /// No range can come in this run: the limit or the sequence's end was reached.
    case exhausted
    /// The window ended first; the item at `neighbourIndex`, at or after the window's first candidate, is the last one
    /// no range starts with, and the next chunk's window reads on from it.
    case windowEnded(neighbourIndex: Int)
    /// The window ended inside a run of events that opened at its first candidate: no item of it ends a run, so
    /// reading on from it gains nothing and only a wider window can make progress.
    case windowFilled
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
    /// A range left the room; the room's next chunk reads on from the cursor (from the oldest end when absent).
    case evicted(EvictedSummary, resumeAt: EvictionCursor?)
    /// The chunk's window held no admissible range; the room's next chunk reads on from the cursor.
    case walked(resumeAt: EvictionCursor)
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

/// Walks a main sequence on from a cursor's item, with each item's boundary token.
enum EvictionResumeQuery: StoreQuery {
    /// From the item at a key (or the next one, when it went) on.
    case fromKey

    /// The sequence, the key and the most items.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64>
    /// One item.
    typealias Row = EvictionWalkItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.order_key, i.kind, i.event_nid, i.gap_id, b.token
        FROM timeline_item AS i
        LEFT JOIN timeline_page_boundary AS b ON b.sequence_id = i.sequence_id AND b.order_key = i.order_key
        WHERE i.sequence_id = ?1 AND i.order_key >= ?2 ORDER BY i.order_key LIMIT ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a main sequence holds an item before a key: a cursor's neighbour that has none opens the sequence.
enum EarlierItemQuery: StoreQuery {
    /// Before a key.
    case before

    /// The sequence and the key.
    typealias Bindings = Parameters<SequenceID, OrderKey>
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT 1 FROM timeline_item WHERE sequence_id = ?1 AND order_key < ?2 LIMIT 1"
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
