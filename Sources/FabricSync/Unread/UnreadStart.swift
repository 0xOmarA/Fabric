package import FabricCore
package import FabricStore

/// Where a conversation's unread messages start (R10): the one answer the New line, the landing of a conversation
/// opened with unread messages and the sidebar's count agree on. It reads what the count reads: the room's stored main
/// count (`room_unread`, the number the sidebar shows), the main timeline's read position by the count's own terms
/// (`ReadPosition`: the own receipts, the own join and the newest own message), and the first event after that position
/// that counts, by the count's own rules (`UnreadRules`). A count of zero means nothing is unread, whatever `m.fully_read`
/// says; `m.fully_read` is still written with the receipt for other clients and is never read here.
///
/// It reads a bounded number of rows whatever the number of unread messages: the stored count (one row), the receipt and
/// join terms, the newest own message near the live end or through the `event_room_sender` index (the own-message term without
/// walking the unread messages), then the events after the position, oldest first, until one counts: only the events
/// that do not count (activity lines, reactions, edits) before the first unread message are passed. A room in which no
/// term marks a position has no line.
///
/// ```swift
/// if case .event(let key) = try UnreadStart.first(room: nid, roomId: room, account: me, in: snapshot) { lineBefore(key) }
/// ```
package enum UnreadStart {
    /// The first unread event of `room`'s main timeline for `account`.
    package static func first(room: RoomNid, roomId: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> UnreadStartPosition
    {
        try first(room: room, roomId: roomId, account: account, prepared: nil, in: snapshot)
    }

    /// The timeline has already read these rules in this snapshot to mark highlighted rows.
    static func first(
        room: RoomNid, roomId: RoomId, account: UserId, prepared: UnreadRules?, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> UnreadStartPosition {
        guard let found = try found(room: room, roomId: roomId, account: account, withoutPosition: .noLine, prepared: prepared, in: snapshot) else {
            return .nothingUnread
        }
        return .event(found.key, found.since)
    }

    /// The first unread event of `room`'s main timeline for `account`, by its ID (Go › Jump to First Unread, which lands
    /// where the New line is); nil when nothing is unread. Where no term marks a read position, so no line is drawn, it is
    /// the first stored event the count counts.
    package static func firstEvent(room: RoomNid, roomId: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> EventId?
    {
        guard let found = try found(room: room, roomId: roomId, account: account, withoutPosition: .fromTheStart, in: snapshot),
            case .interned(let event) = try snapshot.identifier(of: found.event)
        else {
            return nil
        }
        return event
    }

    /// The first unread event: its key, its number and the bar's facts.
    private static func found(
        room: RoomNid, roomId: RoomId, account: UserId, withoutPosition: WithoutPosition, prepared: UnreadRules? = nil,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> (key: OrderKey, event: EventNid, since: UnreadSince)? {
        guard let counted = try mainRow(room, in: snapshot), counted.tally.unread > 0 else {
            return nil
        }
        let walk = try ScopeWalk.prepare(room: room, account: account, markedUnread: .honoured, in: snapshot)
        guard let main = walk.main else {
            return nil
        }
        let position = try ReadPosition.indexed(walk, in: snapshot)
        // No term marks a position (no own receipt, own join or own message is stored): every stored event counts, and a
        // line would sit above whatever history the store happens to hold, so there is none, as before; a jump goes to
        // the first stored event the count counts.
        let after: OrderKey
        switch (position, withoutPosition) {
        case (.at(let at), _): after = at.key
        case (.beforeEverything, .fromTheStart): after = OrderKey(major: .min)
        case (.beforeEverything, .noLine): return nil
        }
        let rules: UnreadRules
        if let prepared {
            rules = prepared
        } else {
            let facts = try AccountCountingFacts.read(account: account, in: snapshot)
            rules = try UnreadRules.prepare(
                room: room, roomId: roomId, account: account, own: walk.own, presence: try RoomMetaStore.presence(of: room, in: snapshot),
                facts: facts, plaintext: DecryptedRelationPlaintext(), in: snapshot)
        }
        // Usually the first event counts. Avoid copying a full page of message bodies just to locate the line.
        var pageSize = MainItemsAfterQuery.firstPageSize
        var page = try snapshot.query(MainItemsAfterQuery.page, Parameters(main, after, Int64(pageSize)))
        while true {
            for item in page {
                guard case .event(let event) = item.content, event.thread == .main else {
                    continue
                }
                if case .counted = try rules.counts(event, in: snapshot) {
                    let sent = try snapshot.query(EventOriginQuery.ofEvent, event.nid).first ?? 0
                    return (
                        event.key, event.nid,
                        UnreadSince(count: counted.tally.unread, atLeast: counted.flags.contains(.capped), firstSent: ServerInstant(milliseconds: sent))
                    )
                }
            }
            guard let last = page.last, page.count == pageSize else {
                return nil
            }
            pageSize = MainItemsAfterQuery.pageSize
            page = try snapshot.query(MainItemsAfterQuery.page, Parameters(main, last.key, Int64(pageSize)))
        }
    }

    /// The unread messages of `room`'s main timeline for `account`, oldest first, at most `limit` of them (the Unreads
    /// view): the events after the read position that the count counts, by the same position and rules as the New line
    /// and the sidebar's number, so the view lists exactly what they say is unread. Empty when nothing is unread.
    package static func unreadEvents(room: RoomNid, roomId: RoomId, account: UserId, limit: Int, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [EventId]
    {
        guard limit > 0, let counted = try mainRow(room, in: snapshot), counted.tally.unread > 0 else {
            return []
        }
        let walk = try ScopeWalk.prepare(room: room, account: account, markedUnread: .honoured, in: snapshot)
        guard let main = walk.main else {
            return []
        }
        // Where no term marks a position, every stored event the count counts is unread, as Jump to First Unread reads it.
        let after: OrderKey
        switch try ReadPosition.indexed(walk, in: snapshot) {
        case .at(let at): after = at.key
        case .beforeEverything: after = OrderKey(major: .min)
        }
        let facts = try AccountCountingFacts.read(account: account, in: snapshot)
        let rules = try UnreadRules.prepare(
            room: room, roomId: roomId, account: account, own: walk.own, presence: try RoomMetaStore.presence(of: room, in: snapshot),
            facts: facts, plaintext: DecryptedRelationPlaintext(), in: snapshot)
        var found: [EventId] = []
        var pageSize = min(MainItemsAfterQuery.pageSize, max(MainItemsAfterQuery.firstPageSize, limit))
        var page = try snapshot.query(MainItemsAfterQuery.page, Parameters(main, after, Int64(pageSize)))
        while true {
            for item in page {
                guard case .event(let event) = item.content, event.thread == .main, case .counted = try rules.counts(event, in: snapshot),
                    case .interned(let id) = try snapshot.identifier(of: event.nid)
                else {
                    continue
                }
                found.append(id)
                if found.count == limit {
                    return found
                }
            }
            guard let last = page.last, page.count == pageSize else {
                return found
            }
            pageSize = MainItemsAfterQuery.pageSize
            page = try snapshot.query(MainItemsAfterQuery.page, Parameters(main, last.key, Int64(pageSize)))
        }
    }

    /// The room's stored main row (the sidebar's number); nil when the room has none.
    private static func mainRow(_ room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UnreadRow? {
        try snapshot.query(UnreadRowsQuery.ofRoom, room).first { $0.row.scope == .timeline(.main) }?.row
    }
}

/// What `UnreadStart` answers where no term marks a read position.
private enum WithoutPosition {
    /// Nothing: no New line.
    case noLine
    /// The first stored event the count counts (Jump to First Unread).
    case fromTheStart
}

/// Where a conversation's unread messages start.
package enum UnreadStartPosition: Sendable, Equatable {
    /// Nothing is unread: no New line, and the conversation opens at its newest message.
    case nothingUnread
    /// The first unread event, by its main-sequence key: the New line sits above it and the conversation opens on it;
    /// with how many are unread and when the first was sent (the bar over the transcript).
    case event(OrderKey, UnreadSince)
}

/// How many messages are unread and since when, as the bar over a conversation's transcript says it (R10).
package struct UnreadSince: Sendable, Equatable {
    /// The unread messages the count counts (the sidebar's number).
    package let count: Int
    /// Whether the count is a lower bound: it stopped at its cap.
    package let atLeast: Bool
    /// When the first unread message was sent.
    package let firstSent: ServerInstant

    /// The facts.
    package init(count: Int, atLeast: Bool, firstSent: ServerInstant) {
        self.count = count
        self.atLeast = atLeast
        self.firstSent = firstSent
    }
}

/// When an event was sent, by its sender's server clock (`origin_server_ts`).
enum EventOriginQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// Milliseconds.
    typealias Row = Int64

    /// The SQL; one row of `event` by its key.
    var sql: StaticString {
        "SELECT origin_ts FROM event WHERE event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a conversation's window is read.
    var heat: StatementHeat { .hot }
}

extension ReadPosition {
    /// The same boundary as a count's scope walk. A receipt or join wins ties
    /// with an own message. The New line can also honor an explicit unread mark.
    static func indexed<Store: UnreadReading & ~Copyable>(
        _ walk: ScopeWalk, scope: TimelineScope = .main, in snapshot: borrowing Store
    ) throws(StoreFailure) -> ReadPositionResult {
        let bound = walk.bound(for: scope)
        if scope == .main, walk.marked != nil, let bound {
            return .at(bound)
        }
        guard let main = walk.main, let own = walk.own else {
            return bound.map(ReadPositionResult.at) ?? .beforeEverything
        }
        let latest: OwnMainEventsNewestQuery.Row?
        switch scope {
        case .main:
            let bindings = Parameters(walk.room, own, main, bound?.key)
            if let recent = try snapshot.query(OwnMainEventsNewestQuery.recent, bindings).first {
                latest = recent
            } else {
                latest = try snapshot.query(OwnMainEventsNewestQuery.ofRoom, bindings).first
            }
        case .thread(let root):
            latest = try snapshot.query(OwnThreadEventQuery.latest, Parameters(root, main, own)).first
        }
        if let row = latest {
            if let bound, row.key <= bound.key { return .at(bound) }
            return .at(EffectiveReadPosition(key: row.key, term: .ownEvent(row.event)))
        }
        return bound.map(ReadPositionResult.at) ?? .beforeEverything
    }
}

/// The items of a main sequence after a key, oldest first, a page at a time.
enum MainItemsAfterQuery: StoreQuery {
    /// One page.
    case page

    /// The sequence, the key the page starts after and the largest number of items to decode.
    typealias Bindings = Parameters<SequenceID, OrderKey, Int64>
    /// One item.
    typealias Row = ScopeItemRow

    /// The first probe for a single unread event.
    static let firstPageSize = 4
    /// Subsequent pages, to skip long runs of reactions, state or thread replies.
    static let pageSize = 128

    /// The SQL; a range of the sequence's key index from the key.
    var sql: StaticString {
        """
        SELECT ti.order_key, ti.kind, ti.gap_id, ti.inserted_commit, e.event_nid, e.sender_nid, e.type,
               e.state_key IS NOT NULL, e.redaction, e.raw, et.thread, et.root_nid, e.decode
        FROM timeline_item AS ti
        LEFT JOIN event AS e ON e.event_nid = ti.event_nid
        LEFT JOIN event_thread AS et ON et.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.order_key > ?2 ORDER BY ti.order_key LIMIT ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a conversation's window is read.
    var heat: StatementHeat { .hot }
}

/// The newest own non-state event in the main sequence. As in `ScopeItemRow`, unresolved threads count as
/// main until assigned to a thread (code 2). Event numbers alone never establish timeline order.
enum OwnMainEventsNewestQuery: StoreQuery {
    /// The newest own message, or a row at or below the receipt or join. In the
    /// latter case the boundary wins and no older messages need to be sought.
    case recent
    /// For an infrequent sender, walk the sender index instead of paging back through everyone else's messages.
    case ofRoom

    /// The room, the account's user, the main sequence and the known boundary.
    typealias Bindings = Parameters<RoomNid, UserNid, SequenceID, OrderKey?>
    /// Only the position of the matching message.
    struct Row: SQLRowDecodable, Sendable {
        let key: OrderKey
        let event: EventNid

        init(row: borrowing RowCursor) throws(StoreFailure) {
            key = try row.orderKey(0)
            event = try row.eventNid(1)
        }
    }

    /// CROSS JOIN keeps each lookup on the intended index even with an ORDER BY on the timeline.
    var sql: StaticString {
        switch self {
        case .recent:
            """
            SELECT ti.order_key, e.event_nid
            FROM (SELECT order_key, event_nid FROM timeline_item
                  WHERE sequence_id = ?3 ORDER BY order_key DESC LIMIT 48) AS ti
            CROSS JOIN event AS e ON e.event_nid = ti.event_nid
            WHERE ti.order_key <= ?4
               OR (e.room_nid = ?1 AND e.sender_nid = ?2 AND e.state_key IS NULL
                   AND NOT EXISTS (SELECT 1 FROM event_thread AS et WHERE et.event_nid = e.event_nid AND et.thread = 2))
            ORDER BY ti.order_key DESC LIMIT 1
            """
        case .ofRoom:
            """
            SELECT ti.order_key, e.event_nid
            FROM event AS e
            CROSS JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
            LEFT JOIN event_thread AS et ON et.event_nid = e.event_nid
            WHERE e.room_nid = ?1 AND e.sender_nid = ?2 AND e.state_key IS NULL AND et.thread IS NOT 2
              AND ti.sequence_id = ?3 AND (?4 IS NULL OR ti.order_key > ?4)
            ORDER BY ti.order_key DESC LIMIT 1
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a conversation's window is read.
    var heat: StatementHeat { .hot }
}

/// The newest own non-state event placed in this thread. Match exactly
/// ThreadEventsNewestQuery's scope, without reading bodies or sorting other senders.
enum OwnThreadEventQuery: StoreQuery {
    case latest
    typealias Bindings = Parameters<EventNid, SequenceID, UserNid>
    typealias Row = OwnMainEventsNewestQuery.Row

    var sql: StaticString {
        """
        SELECT ti.order_key, e.event_nid
        FROM event_thread AS et
        JOIN timeline_item AS ti ON ti.event_nid = et.event_nid
        JOIN event AS e ON e.event_nid = et.event_nid
        WHERE et.root_nid = ?1 AND et.thread = 2 AND ti.sequence_id = ?2
          AND e.sender_nid = ?3 AND e.state_key IS NULL
        ORDER BY ti.order_key DESC LIMIT 1
        """
    }
    var module: SchemaModuleID { .sync }
    var heat: StatementHeat { .hot }
}
