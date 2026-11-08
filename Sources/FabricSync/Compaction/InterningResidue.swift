internal import FabricCore
internal import FabricStore
internal import FabricWork

/// The `event_ref` rows of deleted events that a kept row still named when the events went (DC 16 "Interning", attack
/// R2-PERFORMANCE-07), and their release once nothing names them.
///
/// `EventPurge` deletes an evicted event's `event_ref` row in the same chunk unless a kept row names its integer: a
/// receipt or marker, a relation, a thread, an `event_fetch` row or a participant's row such as a notification
/// candidate not yet pruned. Those rows go later (a receipt moves on, `notify.prune` drops the candidate, an
/// `event_fetch` row is pruned), and nothing else ever looks at the integer again, so without this record the residue
/// would grow with every event an eviction found named, which is most of a busy room's recent history. The purge
/// therefore records each integer it kept for that reason as a `job_mark` of `compaction.interning` (the item is the
/// integer, 8 bytes big-endian, so marks read in integer order), and every compaction run releases the recorded
/// integers that nothing names now: the residue stays bounded by the rows that name it.
///
/// A chunk reads at most the policy's row bound of marks after the run's cursor, so its cost does not grow with the
/// residue (Law 11, DC 17). Per mark: an event whose row is stored again (a page brought it back under its kept
/// integer) or whose `event_ref` row is gone loses its mark; a still-named one keeps it, and the cursor passes it, so
/// a run reads each mark once; an unnamed one loses its `event_ref` row (the greatest integer's row stays,
/// `releaseEventReference`) and its mark.
///
/// ```swift
/// try InterningResidue.record(keptByName, in: &txn)
/// let work = try InterningResidue.releaseChunk(limit: 500, after: &cursor, participants: participants, in: &txn)
/// ```
enum InterningResidue {
    /// The marks' job name: data only, no job of this name is registered; the compaction job reads them.
    static let job = JobName("compaction.interning")

    /// Records `events`, whose rows a purge deleted while a kept row named their integers.
    static func record(_ events: [EventNid], in txn: inout WriteTransaction) throws(StoreFailure) {
        for event in events {
            try JobMarks.add(job: job, item: item(of: event), priority: MarkPriority(0), in: &txn)
        }
    }

    /// One chunk of the release: the marks after `cursor`, at most `limit`. Finished when it found no mark, or when the
    /// marks it read were the last and none was released (a still-named residue costs a run no chunk of its own).
    static func releaseChunk(
        limit: Int, after cursor: inout [UInt8]?, participants: [any EvictionParticipant], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ChunkWork {
        let marks = try txn.query(InterningResidueQuery.after, Parameters(job.rawValue, cursor ?? [], Int64(limit)))
        guard let last = marks.last else {
            return .finished
        }
        var changed = 0
        for mark in marks {
            switch try standing(of: mark, participants: participants, in: txn) {
            case .stillNamed:
                continue
            case .settled:
                try JobMarks.remove(job: job, item: mark, in: &txn)
                changed += 1
            case .unnamed(let event):
                try txn.releaseEventReference(event)
                try JobMarks.remove(job: job, item: mark, in: &txn)
                changed += 1
            }
        }
        cursor = last
        if changed > 0 {
            return .worked(changed)
        }
        return marks.count < limit ? .finished : .scanned
    }

    /// Where the integer of `mark` stands now.
    private static func standing(of mark: [UInt8], participants: [any EvictionParticipant], in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> ResidueStanding
    {
        guard let event = event(of: mark), let room = try txn.query(ResidueEventQuery.room, event).first,
            (try txn.query(ResidueEventQuery.stored, event)).isEmpty
        else {
            return .settled
        }
        if try EventPurge.isNamed(event, room: room, in: txn) {
            return .stillNamed
        }
        for participant in participants where try participant.referencedIntegers(among: [event], room: room, in: txn).contains(event) {
            return .stillNamed
        }
        return .unnamed(event)
    }

    /// The mark item of `event`: its integer, 8 bytes big-endian.
    static func item(of event: EventNid) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: event.value >> (56 - 8 * $0)) }
    }

    /// The integer a mark item holds; absent for an item of another shape, which then settles.
    private static func event(of item: [UInt8]) -> EventNid? {
        guard item.count == 8 else {
            return nil
        }
        let value = item.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
        return try? EventNid(value)
    }
}

/// What a residue mark's integer needs now.
private enum ResidueStanding {
    /// A kept row still names it: the mark stays.
    case stillNamed
    /// The event's row is stored again, or the integer is gone: only the mark goes.
    case settled
    /// Nothing names it: the `event_ref` row goes with the mark.
    case unnamed(EventNid)
}

/// Reads the residue marks after a cursor, in item order (a seek on `job_mark`'s primary key).
enum InterningResidueQuery: StoreQuery {
    /// The marks after an item.
    case after

    /// The job, the cursor item and the most marks.
    typealias Bindings = Parameters<String, [UInt8], Int64>
    /// A mark's item.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT item FROM job_mark WHERE job = ?1 AND item > ?2 ORDER BY item LIMIT ?3" }
    /// `sync`, reading FabricWork's table.
    var module: SchemaModuleID { .sync }
}

/// Reads one residue integer's `event_ref` room and whether its event row is stored.
enum ResidueEventQuery: StoreQuery {
    /// The room the event was received in.
    case room
    /// Whether the event's row is stored.
    case stored

    /// The event.
    typealias Bindings = EventNid
    /// The room for `room`; a hit for `stored`.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .room: "SELECT room_nid FROM event_ref WHERE event_nid = ?1"
        case .stored: "SELECT room_nid FROM event WHERE event_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
