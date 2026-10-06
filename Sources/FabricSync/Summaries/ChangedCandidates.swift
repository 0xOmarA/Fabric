internal import FabricCore
internal import FabricStore

/// The events one commit changed in one room, as the latest-event pointer (DC 10.3) and the activity key
/// (DC 10.4) read them.
///
/// Both ask the same thing of a commit's changed events: the pointer wants the newest candidate by order key,
/// the activity key the newest candidate this sync commit placed by `origin_server_ts`. A catch-up segment
/// places about 20 events per room and most of them are candidates, so deciding candidacy for every one of
/// them, twice, with a rich-text preview each time, dominated the summary's cost. Here each changed event's
/// placement and timestamp are read once (`ChangedPlacementQuery`), both questions walk the placements in
/// their own order and stop at the first candidate, each event's candidacy is decided at most once
/// (`LatestEventReading.qualification`, no preview, no effective-content reads), and the caller builds the
/// preview of the one candidate that is shown.
///
/// ```swift
/// var changes = try ChangedCandidates.read(changed, of: room, reading: reading, in: txn)
/// let newest = try changes.newest(in: txn)                       // the pointer's candidate
/// let bump = try changes.newestBump(placedBy: commit, in: txn)   // the activity key's timestamp
/// ```
struct ChangedCandidates {
    /// The room's main sequence, nil for a room that has none yet.
    let main: SequenceID?
    /// The changed events placed in the main sequence, newest order key first.
    private let placed: [ChangedPlacement]
    /// The candidacy reads.
    private let reading: LatestEventReading
    /// Each event's decided candidacy, so the two questions never decide one event twice.
    private var verdicts: [EventNid: LatestQualification] = [:]

    /// Reads the placements of `events` (the commit's changed events of `room`); events not placed in the
    /// room's main sequence are dropped, since neither question can pick them.
    static func read<Store: SummaryReading & ~Copyable>(
        _ events: [EventNid], of room: RoomNid, reading: LatestEventReading, in store: borrowing Store
    ) throws(StoreFailure) -> ChangedCandidates {
        guard let main = try store.query(MainSequenceQuery.ofRoom, room).first?.sequence else {
            return ChangedCandidates(main: nil, placed: [], reading: reading)
        }
        var placed: [ChangedPlacement] = []
        for event in events {
            if let placement = try store.query(ChangedPlacementQuery.ofEvent, event).first, placement.sequence == main {
                placed.append(ChangedPlacement(event: event, row: placement))
            }
        }
        return ChangedCandidates(main: main, placed: placed.sorted { $0.order > $1.order }, reading: reading)
    }

    /// The newest changed candidate in the main sequence by order key, without its preview.
    mutating func newest<Store: SummaryReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> QualifiedCandidate? {
        for placement in placed {
            if case .candidate(let basis) = try qualification(of: placement.event, in: store) {
                return QualifiedCandidate(event: placement.event, order: placement.order, basis: basis)
            }
        }
        return nil
    }

    /// The `origin_server_ts` of the newest candidate `commit` placed in the main sequence: the timestamp a
    /// sync commit bumps the room with (DC 10.4), nil when it placed none.
    mutating func newestBump<Store: SummaryReading & ~Copyable>(placedBy commit: CommitSeq, in store: borrowing Store)
        throws(StoreFailure) -> Int64?
    {
        let newestFirst = placed.filter { $0.insertedCommit == commit.value }.sorted { $0.timestamp > $1.timestamp }
        for placement in newestFirst {
            if case .candidate = try qualification(of: placement.event, in: store) {
                return placement.timestamp
            }
        }
        return nil
    }

    /// The candidacy of `event`, decided once.
    private mutating func qualification<Store: SummaryReading & ~Copyable>(of event: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> LatestQualification
    {
        if let known = verdicts[event] {
            return known
        }
        let decided = try reading.qualification(of: event, in: store)
        verdicts[event] = decided
        return decided
    }
}

/// One changed event placed in its room's main sequence.
private struct ChangedPlacement {
    /// The event.
    let event: EventNid
    /// Its order key.
    let order: OrderKey
    /// The commit that placed it.
    let insertedCommit: Int64
    /// Its `origin_server_ts`.
    let timestamp: Int64

    /// The placement of `event` from its row.
    init(event: EventNid, row: PlacementRow) {
        self.event = event
        order = row.order
        insertedCommit = row.insertedCommit
        timestamp = row.timestamp
    }
}

/// A candidate found in the main sequence, before its preview is built.
struct QualifiedCandidate {
    /// The event.
    let event: EventNid
    /// Its key.
    let order: OrderKey
    /// What its preview is built from.
    let basis: LatestPreviewBasis
}

/// Where a changed event is placed, with the commit that placed it and its timestamp (hot: per changed event).
enum ChangedPlacementQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The placement.
    typealias Row = PlacementRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.sequence_id, ti.order_key, ti.inserted_commit, e.origin_ts
        FROM timeline_item AS ti JOIN event AS e ON e.event_nid = ti.event_nid
        WHERE ti.event_nid = ?
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per changed event.
    var heat: StatementHeat { .hot }
}

/// A placed event's row.
struct PlacementRow: Sendable, SQLRowDecodable {
    /// The sequence holding it.
    let sequence: SequenceID
    /// Its key.
    let order: OrderKey
    /// The commit that placed it there.
    let insertedCommit: Int64
    /// Its `origin_server_ts`.
    let timestamp: Int64

    /// Decodes `sequence_id, order_key, inserted_commit, origin_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sequence = try row.sequenceID(0)
        order = try row.orderKey(1)
        insertedCommit = try row.int64(2)
        timestamp = try row.int64(3)
    }
}
