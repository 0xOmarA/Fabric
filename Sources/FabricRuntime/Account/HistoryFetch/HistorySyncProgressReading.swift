package import FabricCore
package import FabricSearch
package import FabricStore

/// Reads `HistorySyncProgress` in one snapshot: one statement for the joined conversations (with their latest activity
/// and creation time), one for every main gap, one for search's counters, and one for unfinished threads, then
/// `SearchedHistoryReading`'s four indexed reads per conversation. Nothing walks a conversation's messages.
///
/// | Status | When |
/// |---|---|
/// | done | the main timeline reaches the room's start or the visibility limit and thread history is settled, or its newest gap was left by eviction (the text stays in search) |
/// | failed | its newest gap is `unavailable`, or the sync failed it six times in a row in this process |
/// | not started | only what `/sync` brought is stored above its newest gap, and no page is in flight |
/// | in progress | otherwise; the share is the time from its creation to its latest activity that is covered |
package enum HistorySyncProgressReading {
    /// The progress, with the sync's live state `live`.
    package static func read(live: HistorySyncLive, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> HistorySyncProgress {
        var rows: [JoinedConversationRow] = []
        var rooms: [RoomId] = []
        for row in try snapshot.query(JoinedConversationsQuery.all, NoBindings()) {
            guard let room = try? RoomId(row.room) else {
                continue
            }
            rows.append(row)
            rooms.append(room)
        }
        var newest: [String: MainGapRow] = [:]
        for row in try snapshot.query(MainGapsQuery.joined, NoBindings()) {
            if let known = newest[row.room], known.key.lexicographicallyPrecedes(row.key) == false {
                continue
            }
            newest[row.room] = row
        }
        var counted: [Int64: Int64] = [:]
        for row in try snapshot.query(CoverageCountsQuery.all, NoBindings()) {
            counted[row.room] = row.messages
        }
        let searched = try SearchedHistoryReading.of(rooms, in: snapshot)
        let threads = Set(try ThreadHistoryWork.pending(in: snapshot).map(\.room))
        var conversations: [(latest: Int64, progress: ConversationSyncProgress)] = []
        for (row, room) in zip(rows, rooms) {
            let reach = searched[room] ?? .nothing
            let facts = ConversationFacts(
                messages: Int(counted[row.nid] ?? 0), searched: reach, newestGap: NewestGap(newest[row.room]), created: row.created,
                latest: row.latest, inFlight: live.inFlight.contains(room), failed: live.failed[room], threadsPending: threads.contains(room))
            conversations.append((row.latest ?? Int64.min, facts.progress(of: room)))
        }
        let ordered = conversations.sorted { lhs, rhs in
            lhs.latest != rhs.latest ? lhs.latest > rhs.latest : lhs.progress.room.rawValue < rhs.progress.room.rawValue
        }
        return HistorySyncProgress(state: live.state, conversations: ordered.map(\.progress))
    }
}

/// What a conversation's newest main gap says about its sync.
package enum NewestGap: Sendable, Equatable {
    /// No gap.
    case none
    /// A gap the sync may fetch.
    case open
    /// A gap the server answered three times without progress.
    case unavailable
    /// A gap eviction left: its text stays in search.
    case evicted

    /// The kind of `row`.
    init(_ row: MainGapRow?) {
        guard let row else {
            self = .none
            return
        }
        if row.cause == GapCauseCode.eviction {
            self = .evicted
        } else if row.fill == GapFillCode.unavailable {
            self = .unavailable
        } else {
            self = .open
        }
    }
}

/// What the reading knows of one conversation.
package struct ConversationFacts: Sendable {
    /// Counted messages stored.
    let messages: Int
    /// How far back search covers it.
    let searched: SearchedHistory
    /// Its newest main gap.
    let newestGap: NewestGap
    /// Origin time of its `m.room.create`, if stored.
    let created: Int64?
    /// Its latest activity, if known.
    let latest: Int64?
    /// Whether a page of it is in flight.
    let inFlight: Bool
    /// The sync's failure of it in this process, if it failed six times in a row.
    let failed: HistorySyncFailure?
    /// Whether thread history still needs work.
    let threadsPending: Bool

    /// Facts from their parts.
    package init(
        messages: Int, searched: SearchedHistory, newestGap: NewestGap, created: Int64?, latest: Int64?, inFlight: Bool = false,
        failed: HistorySyncFailure? = nil, threadsPending: Bool = false
    ) {
        self.messages = messages
        self.searched = searched
        self.newestGap = newestGap
        self.created = created
        self.latest = latest
        self.inFlight = inFlight
        self.failed = failed
        self.threadsPending = threadsPending
    }

    /// Its progress.
    package func progress(of room: RoomId) -> ConversationSyncProgress {
        let covered: ServerInstant?
        switch searched {
        case .back(let instant), .notDownloaded(let instant): covered = instant
        case .all, .nothing: covered = nil
        }
        if case .all(let end) = searched {
            let status: ConversationSyncStatus = if threadsPending {
                // The room's time span is covered while the exact number of outstanding replies is unknown.
                failed.map(ConversationSyncStatus.failed) ?? .inProgress(fractionDone: 0.99)
            } else {
                .done
            }
            return ConversationSyncProgress(
                room: room, messagesOnDevice: messages, beginning: .reached(end), coveredBack: nil,
                remaining: threadsPending ? .unknown : .none, status: status)
        }
        if newestGap == .evicted {
            return ConversationSyncProgress(
                room: room, messagesOnDevice: messages, beginning: .notReached, coveredBack: covered, remaining: .none, status: .done)
        }
        let status: ConversationSyncStatus
        if newestGap == .unavailable {
            status = .failed(.serverGaveNothing)
        } else if let failed {
            status = .failed(failed)
        } else if case .back = searched {
            status = .inProgress(fractionDone: share(covered: covered))
        } else if inFlight {
            status = .inProgress(fractionDone: share(covered: covered))
        } else {
            status = .notStarted
        }
        return ConversationSyncProgress(
            room: room, messagesOnDevice: messages, beginning: .notReached, coveredBack: covered, remaining: remaining(covered: covered),
            status: status)
    }

    /// The share of the room's lifetime (creation to latest activity) covered, below 1 while a gap remains; 0 when the
    /// creation time or what is covered is not known.
    private func share(covered: ServerInstant?) -> Double {
        guard let created, let latest, let covered, latest > created else {
            return 0
        }
        let fraction = Double(latest - max(covered.milliseconds, created)) / Double(latest - created)
        return min(max(fraction, 0), 0.99)
    }

    /// The messages left, from the stored messages' rate over the span they cover, carried back to the creation.
    private func remaining(covered: ServerInstant?) -> HistoryRemaining {
        guard case .back = searched, let created, let latest, let covered, messages > 0 else {
            return .unknown
        }
        let span = max(latest - covered.milliseconds, 3_600_000)
        let left = max(covered.milliseconds - created, 0)
        return .estimated(messages: Int((Double(messages) * Double(left) / Double(span)).rounded()))
    }
}

/// One joined conversation.
struct JoinedConversationRow: SQLRowDecodable, Sendable {
    /// The room's integer.
    let nid: Int64
    /// The room ID.
    let room: String
    /// `room_summary.bump_ts`.
    let latest: Int64?
    /// The origin time of its `m.room.create`.
    let created: Int64?

    /// Decodes `room_nid, room_id, bump_ts, created`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        room = try row.text(1)
        latest = try row.optionalInt64(2)
        created = try row.optionalInt64(3)
    }
}

/// Every joined conversation (spaces left out) with its latest activity and the origin time of its creation event,
/// through `room_state`'s primary key.
enum JoinedConversationsQuery: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One conversation.
    typealias Row = JoinedConversationRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.room_nid, r.room_id, y.bump_ts, ce.origin_ts
        FROM room_meta AS m
        JOIN room_ref AS r ON r.room_nid = m.room_nid
        LEFT JOIN room_summary AS y ON y.room_nid = m.room_nid
        LEFT JOIN room_state AS cs ON cs.room_nid = m.room_nid AND cs.type = 'm.room.create' AND cs.state_key = ''
        LEFT JOIN event AS ce ON ce.event_nid = cs.event_nid
        WHERE m.own_membership = 1 AND COALESCE(y.kind, 1) != 2
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
}

/// One room's counted messages.
struct CoverageCountsRow: SQLRowDecodable, Sendable {
    /// The room's integer.
    let room: Int64
    /// Indexed, pending, waiting for keys and unindexable.
    let messages: Int64

    /// Decodes `room_nid, messages`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.int64(0)
        messages = try row.int64(1)
    }
}

/// Search's counters of every room: every counted message stored has exactly one standing (DC 14.4).
enum CoverageCountsQuery: StoreQuery {
    /// All rooms.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = CoverageCountsRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, indexed + pending + undecryptable + unindexable FROM search_coverage" }
    /// The search module's tables.
    var module: SchemaModuleID { .search }
}
