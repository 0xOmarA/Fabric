/// The marks a write transaction added since each open savepoint, so rolling a savepoint back takes back exactly
/// those marks.
///
/// Saving the whole dirty set at every savepoint and restoring it on failure would be simpler, but the first mark
/// recorded after the save then copies every mark of the transaction, once per room: quadratic in a segment of many
/// rooms (DC 4.1, 6.4). The journal records only marks that were new when added, so a mark held before the
/// savepoint survives its rollback, and a release of the outermost savepoint empties it.
struct SavepointJournal {
    /// The journal length when each open savepoint began, innermost last.
    private var openings: [Int] = []
    /// Every new mark added since the outermost open savepoint began, in order.
    private var entries: [JournalEntry] = []

    /// An empty journal with no savepoint open.
    init() {}

    /// Starts journaling for a savepoint nested in any already open.
    mutating func open() {
        openings.append(entries.count)
    }

    /// Records a new mark when a savepoint is open; outside every savepoint nothing can take it back, so nothing is
    /// kept.
    mutating func record(_ entry: JournalEntry) {
        guard !openings.isEmpty else {
            return
        }
        entries.append(entry)
    }

    /// Ends the innermost savepoint successfully: its marks now belong to the enclosing savepoint, or to the
    /// transaction when it was the outermost.
    mutating func release() {
        guard openings.popLast() != nil else {
            return
        }
        if openings.isEmpty {
            entries.removeAll(keepingCapacity: true)
        }
    }

    /// Ends the innermost savepoint by rolling it back: returns the marks it added, newest first, and forgets them.
    mutating func rollBack() -> [JournalEntry] {
        guard let start = openings.popLast() else {
            return []
        }
        let undone = Array(entries[start...].reversed())
        entries.removeSubrange(start...)
        return undone
    }
}

/// One mark a savepoint added.
enum JournalEntry {
    /// A mark added to the transaction's dirty set.
    case dirty(DirtyMark)
    /// Marks a projection stage took from its backlog in one successful run; a rollback gives them back.
    case taken(ProjectionStage, DirtySet)
}
