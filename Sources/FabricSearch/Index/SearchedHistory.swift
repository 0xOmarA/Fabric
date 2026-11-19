package import FabricCore
package import FabricStore

/// How far back search covers one conversation (search spec C4 and C6; `docs/research/search-coverage.md` 2.4): the
/// coverage note's "Searched back to March 2024 in 3 conversations" and its per-conversation list read this.
///
/// It is read from the room's main timeline, the history this Mac holds: search covers exactly the stored events (DC
/// 14.1), so the oldest event with nothing missing between it and the live end is how far back a search reaches. A
/// gap anywhere in the main timeline means older history is missing there; the newest gap is the one that limits.
///
/// ```swift
/// let reach = try SearchedHistoryReading.of([room], in: snapshot)[room]   // .back(to: ServerInstant(...))
/// ```
package enum SearchedHistory: Sendable, Equatable {
    /// All of it: the main timeline has no gap and ends at the room's start or at the person's visibility limit.
    case all(SearchedHistoryEnd)
    /// Back to the origin time of the oldest event above the newest gap; older history is not on this Mac, and some
    /// of what is was paged in (scrolled to, or fetched for search).
    case back(to: ServerInstant)
    /// Back to the origin time of the oldest event above the newest gap, and nothing older than what sync brought was
    /// ever paged in: the oldest event the main timeline holds arrived by `/sync` (live, catch-up or the sign-in
    /// snapshot). Spec C4's "History not downloaded".
    case notDownloaded(back: ServerInstant)
    /// Nothing is searched: the room has no main timeline here, or no event above its newest gap.
    case nothing
}

/// Where a fully covered conversation's history ends.
package enum SearchedHistoryEnd: Sendable, Equatable {
    /// The room's first event.
    case roomStart
    /// The oldest event the person may read (history visibility).
    case visibilityLimit
}

/// Reads `SearchedHistory` per room in a snapshot: four indexed reads per room (the main sequence, its newest gap
/// through the gap table, the first event above that gap, and the oldest event of the sequence with how it arrived),
/// so the cost does not grow with the room's history.
package enum SearchedHistoryReading {
    /// How far back each of `rooms` is covered; a room this store never interned is `nothing`.
    package static func of(_ rooms: [RoomId], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId: SearchedHistory] {
        var result: [RoomId: SearchedHistory] = [:]
        for room in rooms {
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                result[room] = .nothing
                continue
            }
            result[room] = try reach(of: nid, in: snapshot)
        }
        return result
    }

    /// The reach of one interned room.
    private static func reach(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchedHistory {
        guard let sequence = try snapshot.query(MainSequenceQuery.ofRoom, room).first else {
            return .nothing
        }
        guard let gap = try snapshot.query(NewestGapQuery.inSequence, sequence).first else {
            switch try snapshot.query(TopItemQuery.ofRoom, room).first?.reach {
            case .reachesRoomStart?: return .all(.roomStart)
            case .reachesVisibilityLimit?: return .all(.visibilityLimit)
            case .gapsRemain?, nil: return .nothing
            }
        }
        guard let origin = try snapshot.query(FirstEventAboveQuery.inSequence, Parameters(sequence, gap)).first else {
            return .nothing
        }
        let instant = ServerInstant(milliseconds: max(origin, 0))
        let oldest = try snapshot.query(OldestEventArrivalQuery.inSequence, sequence).first
        return oldest.map(SyncArrival.isSync) == true ? .notDownloaded(back: instant) : .back(to: instant)
    }
}

/// The main sequence of a room.
enum MainSequenceQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The sequence ID.
    typealias Row = Int64

    /// The SQL, through `timeline_sequence_main`.
    var sql: StaticString { "SELECT sequence_id FROM timeline_sequence WHERE room_nid = ? AND role = 1" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// The order key of a sequence's newest gap item, through the gap table's sequence index and the item's gap index:
/// `CROSS JOIN` keeps SQLite from starting at the items, which would walk every item above the gap (the planner's own
/// choice, measured as 2,172 steps for 300 events above a gap against 93 for 3).
enum NewestGapQuery: StoreQuery {
    /// In one sequence.
    case inSequence

    /// The sequence.
    typealias Bindings = Int64
    /// The order key.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.order_key FROM timeline_gap AS g CROSS JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        WHERE g.sequence_id = ?1 AND ti.sequence_id = ?1 ORDER BY ti.order_key DESC LIMIT 1
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// The origin time of the first event item above an order key, by the item table's primary key, then the event's
/// (`CROSS JOIN`: the items first).
enum FirstEventAboveQuery: StoreQuery {
    /// In one sequence.
    case inSequence

    /// The sequence and the order key.
    typealias Bindings = Parameters<Int64, [UInt8]>
    /// `origin_ts`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.origin_ts FROM timeline_item AS ti CROSS JOIN event AS e ON e.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.order_key > ?2 AND ti.kind = 1 ORDER BY ti.order_key LIMIT 1
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// How the oldest event of a sequence arrived (`event.first_arrival`), by the item table's primary key from the bottom,
/// then the event's.
enum OldestEventArrivalQuery: StoreQuery {
    /// In one sequence.
    case inSequence

    /// The sequence.
    typealias Bindings = Int64
    /// `first_arrival`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.first_arrival FROM timeline_item AS ti CROSS JOIN event AS e ON e.event_nid = ti.event_nid
        WHERE ti.sequence_id = ?1 AND ti.kind = 1 ORDER BY ti.order_key LIMIT 1
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// The `event.first_arrival` codes of `/sync` (FabricSync's `Arrival`: 1 live, 2 catch-up, 3 the sign-in snapshot),
/// which FabricSearch reads without importing FabricSync (DC 1.3).
enum SyncArrival {
    /// Whether `code` is an arrival by `/sync`.
    static func isSync(_ code: Int64) -> Bool {
        (1...3).contains(code)
    }
}
