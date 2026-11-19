package import FabricCore
package import FabricSearch
package import FabricStore

/// One joined conversation whose main timeline still has a gap, as the history fetch plans it.
package struct HistoryFetchCandidate: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// How far back search covers it now (`SearchedHistory`, never `.all` for a candidate).
    package let searched: SearchedHistory
    /// When the person last opened it (homeserver time), if ever.
    package let opened: ServerInstant?

    /// A candidate from its parts.
    package init(room: RoomId, searched: SearchedHistory, opened: ServerInstant?) {
        self.room = room
        self.searched = searched
        self.opened = opened
    }

    /// The origin time of the oldest event with nothing missing above it; nil when nothing lies above the newest gap.
    var coveredBack: ServerInstant? {
        switch searched {
        case .back(let instant), .notDownloaded(let instant): instant
        case .all, .nothing: nil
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
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [HistoryFetchCandidate] {
        var newest: [String: (key: [UInt8], fill: Int64, cause: Int64, opened: Int64?)] = [:]
        for row in try snapshot.query(MainGapsQuery.joined, NoBindings()) {
            if let known = newest[row.room], known.key.lexicographicallyPrecedes(row.key) == false {
                continue
            }
            newest[row.room] = (row.key, row.fill, row.cause, row.opened)
        }
        let open = newest.filter { $0.value.fill != GapFillCode.unavailable && $0.value.cause != GapCauseCode.eviction }.keys.sorted()
        var rooms: [RoomId] = []
        for id in open {
            guard let room = try? RoomId(id) else {
                continue
            }
            rooms.append(room)
        }
        let searched = try SearchedHistoryReading.of(rooms, in: snapshot)
        return rooms.compactMap { room in
            guard let reach = searched[room], let entry = newest[room.rawValue] else {
                return nil
            }
            if case .all = reach {
                return nil
            }
            return HistoryFetchCandidate(room: room, searched: reach, opened: entry.opened.map { ServerInstant(milliseconds: $0) })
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

    /// Decodes `room_id, order_key, fill, cause, opened_ms`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        key = try row.blob(1)
        fill = try row.int64(2)
        cause = try row.int64(3)
        opened = try row.optionalInt64(4)
    }
}

/// Every gap of every joined room's main sequence, from the gap table (small: one row per gap), never from the items.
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
        SELECT r.room_id, ti.order_key, g.fill, g.cause, o.opened_ms
        FROM timeline_gap AS g
        CROSS JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        CROSS JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id
        JOIN room_meta AS m ON m.room_nid = s.room_nid
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        LEFT JOIN room_opened AS o ON o.room_nid = s.room_nid
        WHERE s.role = 1 AND m.own_membership = 1
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// The order of the history fetch (`docs/research/search-coverage.md` 2.2): what the person is likeliest to search
/// first.
///
/// - A conversation the person asked for ("Download Older Messages", a search's scope) goes first.
/// - Then age bands, newest first: every conversation is covered back 30 days before any goes further than that, then
///   180 days, then two years. Within a band, the conversation opened most recently first, never-opened ones last, then
///   room ID.
/// - Beyond the last band, the conversation covered least far back goes first: each page moves the one it fetched behind
///   the others, so one conversation with a huge history never starves the rest.
/// - A conversation with no event above its newest gap counts as covered back to now: it goes first in the first band.
package struct HistoryFetchOrder: Sendable {
    /// The band horizons, newest first.
    package static let bands: [Duration] = [.seconds(30 * 86_400), .seconds(180 * 86_400), .seconds(730 * 86_400)]

    /// The next room to page, among `candidates` that `eligible` admits, at `now`; nil when none.
    package static func next(
        _ candidates: [HistoryFetchCandidate], now: ServerInstant, asked: [RoomId], eligible: (RoomId) -> Bool
    ) -> RoomId? {
        let open = candidates.filter { eligible($0.room) }
        for room in asked where open.contains(where: { $0.room == room }) {
            return room
        }
        let ranked = open.map { candidate in
            (candidate: candidate, band: band(of: candidate, now: now))
        }
        return ranked.min { lhs, rhs in
            if lhs.band != rhs.band {
                return lhs.band < rhs.band
            }
            if lhs.band == bands.count {
                let left = lhs.candidate.coveredBack?.milliseconds ?? Int64.max
                let right = rhs.candidate.coveredBack?.milliseconds ?? Int64.max
                if left != right {
                    return left > right
                }
            }
            let left = lhs.candidate.opened?.milliseconds ?? Int64.min
            let right = rhs.candidate.opened?.milliseconds ?? Int64.min
            if left != right {
                return left > right
            }
            return lhs.candidate.room.rawValue < rhs.candidate.room.rawValue
        }?.candidate.room
    }

    /// The first band whose horizon the candidate is not yet covered back to; `bands.count` beyond the last.
    static func band(of candidate: HistoryFetchCandidate, now: ServerInstant) -> Int {
        guard let covered = candidate.coveredBack else {
            return 0
        }
        for (index, horizon) in bands.enumerated() {
            let limit = now.milliseconds - Int64(horizon.components.seconds) * 1_000
            if covered.milliseconds > limit {
                return index
            }
        }
        return bands.count
    }
}
