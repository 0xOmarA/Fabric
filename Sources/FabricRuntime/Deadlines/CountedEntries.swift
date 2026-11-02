internal import FabricCore

/// A table whose entries count in a census counter (backbone 6.4, CR-W13-70): every change moves the counter by the
/// table's size change and the table's deinit takes its entries out, so the count always equals what the owner holds and
/// returns to the baseline when the owner goes. `LedgerDeadlines` keeps its schedule in one (`deadlines.ledger`).
///
/// Not `Sendable`: it belongs to one actor, as the dictionary it replaces did.
///
/// ```swift
/// private let schedule = CountedEntries<LedgerDeadline, DeadlineStanding>(counting: census.counter(CensusName("deadlines.ledger")))
/// schedule[deadline] = .fired
/// ```
final class CountedEntries<Key: Hashable, Value> {
    /// The entries.
    private(set) var entries: [Key: Value] = [:]
    /// The census counter that follows `entries.count`.
    private let counter: LiveCounter

    /// An empty table counting its entries in `counter`.
    init(counting counter: LiveCounter) {
        self.counter = counter
    }

    /// The value of `key`; setting `nil` removes the entry.
    subscript(key: Key) -> Value? {
        get { entries[key] }
        set {
            let before = entries.count
            entries[key] = newValue
            counter.moved(from: before, to: entries.count)
        }
    }

    /// The keys held now: a copy, so a caller may remove entries while it walks them.
    var keys: [Key] {
        Array(entries.keys)
    }

    /// The owner is gone with every entry.
    deinit {
        counter.moved(from: entries.count, to: 0)
    }
}
