package import FabricCore
package import FabricSearch
package import FabricStore
package import FabricSync

/// One joined conversation whose main timeline still has a gap, as the history fetch plans it.
package struct HistoryFetchCandidate: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// How far back search covers it now (`SearchedHistory`, never `.all` for a candidate).
    package let searched: SearchedHistory
    /// When the person last opened it (homeserver time), if ever.
    package let opened: ServerInstant?
    /// Whether it is a direct conversation.
    package let direct: Bool
    /// Its latest activity (the room list's clamped `bump_ts`), if known.
    package let latest: ServerInstant?
    /// A notification fill is already scheduled for this exact gap. A reader's explicit
    /// request still goes first, as does a retry after a page failed.
    package let awaitingNotificationPage: Bool

    /// A candidate from its parts.
    package init(
        room: RoomId, searched: SearchedHistory, opened: ServerInstant?, direct: Bool = false, latest: ServerInstant? = nil,
        awaitingNotificationPage: Bool = false
    ) {
        self.room = room
        self.searched = searched
        self.opened = opened
        self.direct = direct
        self.latest = latest
        self.awaitingNotificationPage = awaitingNotificationPage
    }

    /// The origin time of the oldest event with nothing missing above it; nil when nothing lies above the newest gap.
    var coveredBack: ServerInstant? {
        switch searched {
        case .back(let instant), .notDownloaded(let instant): instant
        case .all, .nothing: nil
        }
    }

    /// Whether only what `/sync` brought is stored above its newest gap (or nothing is): its recent messages have not
    /// been fetched yet, so it belongs to the fetch's first tier.
    var needsRecent: Bool {
        switch searched {
        case .notDownloaded, .nothing: true
        case .back, .all: false
        }
    }
}

/// Reads the candidates in a snapshot: every joined room whose newest main gap is neither `unavailable` (the controller
/// made it so after three answers without progress, or a definitive refusal: the fetch never asks a server again for it
/// in this store) nor left by eviction (the store's budget removed those events after they were stored, and what search
/// may show of them stays in the search file, vouched for by `search_kept`; fetching them again would only feed the next
/// eviction), with how far back it is searched and when it was opened. One row per gap of a
/// main sequence, then one `SearchedHistoryReading` per room; complete rooms never appear, so a complete room is never
/// asked for again.
package enum HistoryFetchCandidates {
    /// The candidates, in room ID order.
    package static func read(
        in snapshot: borrowing ReadTransaction, notificationPages: HistoryFetchParts.NotificationPages? = nil
    ) throws(StoreFailure) -> [HistoryFetchCandidate] {
        var newest: [String: MainGapRow] = [:]
        for row in try snapshot.query(MainGapsQuery.joined, NoBindings()) {
            if let known = newest[row.room], known.key.lexicographicallyPrecedes(row.key) == false {
                continue
            }
            newest[row.room] = row
        }
        let open = newest.filter { $0.value.fill != GapFillCode.unavailable && $0.value.cause != GapCauseCode.eviction }.keys.sorted()
        var rooms: [RoomId] = []
        for id in open {
            guard let room = try? RoomId(id) else {
                continue
            }
            rooms.append(room)
        }
        guard !rooms.isEmpty else { return [] }
        let reserved = try notificationPages?(snapshot) ?? []
        let searched = try SearchedHistoryReading.of(rooms, in: snapshot)
        return rooms.compactMap { room in
            guard let reach = searched[room], let entry = newest[room.rawValue] else {
                return nil
            }
            if case .all = reach {
                return nil
            }
            return HistoryFetchCandidate(
                room: room, searched: reach, opened: entry.opened.map { ServerInstant(milliseconds: $0) }, direct: entry.direct,
                latest: entry.latest.map { ServerInstant(milliseconds: $0) },
                awaitingNotificationPage: entry.attempts == 0 && reserved.contains(entry.gap))
        }
    }
}

/// `timeline_gap.cause` codes the plan reads (`GapCause`).
enum GapCauseCode {
    /// Events the store's budget evicted (DC 16).
    static let eviction: Int64 = 6
}

/// `timeline_gap.fill` codes the plan reads (`GapFill`).
enum GapFillCode {
    /// No page will be asked for this gap.
    static let unavailable: Int64 = 3
}

/// One gap of a joined room's main sequence.
struct MainGapRow: SQLRowDecodable, Sendable {
    /// The room ID.
    let room: String
    /// The gap item's order key.
    let key: [UInt8]
    /// `timeline_gap.fill`.
    let fill: Int64
    /// `timeline_gap.cause`.
    let cause: Int64
    /// `room_opened.opened_ms`, if the room was ever opened.
    let opened: Int64?
    /// `room_summary.directness` is direct (2).
    let direct: Bool
    /// `room_summary.bump_ts`, when the room has a summary.
    let latest: Int64?
    /// The gap the next page will ask for and any failed attempts.
    let gap: GapID
    let attempts: Int64

    /// Decodes `room_id, order_key, fill, cause, opened_ms, directness, bump_ts, gap_id, attempts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        key = try row.blob(1)
        fill = try row.int64(2)
        cause = try row.int64(3)
        opened = try row.optionalInt64(4)
        direct = try row.optionalInt64(5) == 2
        latest = try row.optionalInt64(6)
        gap = try row.gapID(7)
        attempts = try row.int64(8)
    }
}

/// Every gap of every joined room's main sequence, from the gap table (small: one row per gap), never from the items;
/// spaces are left out (a space's timeline holds its structure, not a conversation).
enum MainGapsQuery: StoreQuery {
    /// Joined rooms (`own_membership` 1).
    case joined

    /// None.
    typealias Bindings = NoBindings
    /// One gap.
    typealias Row = MainGapRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, ti.order_key, g.fill, g.cause, o.opened_ms, y.directness, y.bump_ts, g.gap_id, g.attempts
        FROM timeline_gap AS g
        CROSS JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        CROSS JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id
        JOIN room_meta AS m ON m.room_nid = s.room_nid
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        LEFT JOIN room_opened AS o ON o.room_nid = s.room_nid
        LEFT JOIN room_summary AS y ON y.room_nid = s.room_nid
        WHERE s.role = 1 AND m.own_membership = 1 AND COALESCE(y.kind, 1) != 2
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// The order of the history sync (owner 2026-11-22: "the newest messages sync first and then the older ones").
///
/// - A conversation the person asked for (opened with a gap on screen, Retry, a search's scope) goes first.
/// - Then the **recent tier**: every conversation of which only what `/sync` brought is stored gets its newest page
///   before any conversation gets an older one. Among them: opened most recently first (never opened last), then direct
///   conversations, then the latest activity, then room ID.
/// - Then the **older tier**, newest first across conversations: the conversation whose history with nothing missing
///   reaches the newest point in time goes next, so the sync walks back through all conversations together and one with
///   a huge history never starves the rest. Ties: opened most recently, then room ID. A gap a limited sync left after
///   the Mac was away is a conversation's newest gap, so it lies near the present and is filled before older history.
package struct HistoryFetchOrder: Sendable {
    /// The next room to page, among `candidates` that `eligible` admits; nil when none.
    package static func next(_ candidates: [HistoryFetchCandidate], asked: [RoomId], eligible: (RoomId) -> Bool) -> RoomId? {
        let open = candidates.filter { eligible($0.room) }
        for room in asked where open.contains(where: { $0.room == room }) {
            return room
        }
        return open.lazy.filter { !$0.awaitingNotificationPage }.min(by: precedes)?.room
    }

    /// Whether `lhs` is paged before `rhs`.
    static func precedes(_ lhs: HistoryFetchCandidate, _ rhs: HistoryFetchCandidate) -> Bool {
        if lhs.needsRecent != rhs.needsRecent {
            return lhs.needsRecent
        }
        if !lhs.needsRecent {
            let left = lhs.coveredBack?.milliseconds ?? Int64.max
            let right = rhs.coveredBack?.milliseconds ?? Int64.max
            if left != right {
                return left > right
            }
        }
        let leftOpened = lhs.opened?.milliseconds ?? Int64.min
        let rightOpened = rhs.opened?.milliseconds ?? Int64.min
        if leftOpened != rightOpened {
            return leftOpened > rightOpened
        }
        if lhs.needsRecent {
            if lhs.direct != rhs.direct {
                return lhs.direct
            }
            let left = lhs.latest?.milliseconds ?? Int64.min
            let right = rhs.latest?.milliseconds ?? Int64.min
            if left != right {
                return left > right
            }
        }
        return lhs.room.rawValue < rhs.room.rawValue
    }
}
