internal import Synchronization

/// The in-memory work of one write transaction's commit bookkeeping: the entries its dirty set, every set built from
/// it, its projection backlog and its savepoint journal handled one at a time (DC 4.1, 6.4).
///
/// The count lives in one object the transaction owns and its dirty set carries, rather than inside each `DirtySet`
/// value, so an operation that walks the transaction's marks adds its walk here whatever value it returns: narrowing
/// the result (one room's partition, a few kinds) cannot restart the count, and no walk is lost with an intermediate
/// value. SQLite steps do not see this work, so tests compare it across segment sizes (`WriteTransaction.bookkeepingVisits`,
/// docs/TESTING.md rule 4). It decides nothing and never takes part in equality.
final class BookkeepingTally: Sendable {
    /// The entries handled so far. Atomic because a `DirtySet` is `Sendable` and carries this object with it.
    private let entries = Atomic<Int64>(0)

    /// A tally at zero, for a transaction that has just begun.
    init() {}

    /// The entries handled so far.
    var visits: Int64 {
        entries.load(ordering: .relaxed)
    }

    /// Adds `count` entries handled one at a time.
    func add(_ count: Int) {
        entries.wrappingAdd(Int64(count), ordering: .relaxed)
    }
}

/// Where the work of the operations on a `DirtySet` is counted.
enum VisitCounting: Sendable {
    /// Nowhere: a set built outside a write transaction (a consumer's, or a commit's published change set, which
    /// outlives its transaction).
    case uncounted
    /// In the tally of the write transaction whose marks the set holds or was built from.
    case tallied(BookkeepingTally)

    /// Adds `count` entries handled one at a time to the tally, if there is one.
    func add(_ count: Int) {
        if case .tallied(let tally) = self {
            tally.add(count)
        }
    }

    /// This counting, or `other`'s when this one counts nothing: a set built from a transaction's marks stays
    /// counted in that transaction's tally, even when it started empty outside it.
    func joined(_ other: VisitCounting) -> VisitCounting {
        switch self {
        case .tallied: self
        case .uncounted: other
        }
    }
}
