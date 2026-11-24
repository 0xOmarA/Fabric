package import FabricStore

/// The fixed rules of the compaction job (DC 16): when it runs again and how much one chunk deletes of what may go
/// (forgotten rooms, negative fetch records, notification history kept by count). No message is ever removed because
/// the store grew (owner 2026-11-23): there is no eviction, so no room or event count is part of the policy.
///
/// Production uses `standard`; tests lower the numbers. The budget is only the basis of notification history's share
/// (`EvictionParticipant.budgetTrimmed`); a policy may replace it (`BudgetSource.fixed`) for tests.
///
/// ```swift
/// let job = CompactionJob(account: me, participants: participants, clock: clock, policy: .standard, checkpointer: wal)
/// ```
package struct CompactionPolicy: Sendable, Equatable {
    /// Where the budget comes from.
    package let budget: BudgetSource
    /// Commits after which a run starts whatever the store's size.
    package let periodCommits: Int64
    /// Rows one pruning or forgotten-room chunk deletes at most.
    package let rowsPerChunk: Int
    /// Commits after which a negative `event_fetch` row is pruned.
    package let negativeFetchCommits: Int64

    /// DC 16: the stored budget, a run every 20,000 commits.
    package static let standard = CompactionPolicy(budget: .stored, periodCommits: 20_000, rowsPerChunk: 500, negativeFetchCommits: 100_000)

    /// A policy from its parts; counts below one are raised to one, so every chunk can make progress.
    package init(budget: BudgetSource, periodCommits: Int64, rowsPerChunk: Int, negativeFetchCommits: Int64) {
        self.budget = budget
        self.periodCommits = max(periodCommits, 1)
        self.rowsPerChunk = max(rowsPerChunk, 1)
        self.negativeFetchCommits = max(negativeFetchCommits, 1)
    }
}

/// Where a compaction run reads the store budget.
package enum BudgetSource: Sendable, Equatable {
    /// The user's setting in `compaction_state` (default 4 GB).
    case stored
    /// A fixed budget (tests and the host's `evict` line).
    case fixed(StoreBytes)
}

/// A size of the account store in bytes; never negative.
package struct StoreBytes: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The bytes.
    package let value: Int64

    /// A size; a negative count is refused.
    package init(_ value: Int64) throws(StoreBytesError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// A count that is known to be valid (page counts times page sizes, constants).
    init(clamping value: Int64) {
        self.value = max(value, 0)
    }

    /// The default store budget: 4 GB (DC 16).
    package static let defaultBudget = StoreBytes(clamping: 4_000_000_000)

    /// Orders by size.
    package static func < (lhs: StoreBytes, rhs: StoreBytes) -> Bool { lhs.value < rhs.value }

    /// `<n> bytes`.
    package var description: String { "\(value) bytes" }
}

/// Why a store size could not be made.
package enum StoreBytesError: Error, Sendable, Equatable {
    /// The count was negative.
    case negative(Int64)
}

/// The storage settings stored in the compaction record (DC 16). Since 2026-11-23 neither removes anything: the budget is
/// only the basis of notification history's share, and `encryptedHistory`, the old "Keep all encrypted history on this
/// Mac", is read and ignored (every message of every conversation stays).
package struct StorageSettings: Sendable, Equatable {
    /// The basis of notification history's share of the store.
    package let budget: StoreBytes
    /// The old encrypted-history choice, kept as stored and ignored.
    package let encryptedHistory: EncryptedHistoryRetention

    /// 4 GB, encrypted history evictable (attack R1-P13).
    package static let defaults = StorageSettings(budget: .defaultBudget, encryptedHistory: .evictable)

    /// Settings from their parts; a zero budget is raised to one byte, which the table's `CHECK` requires.
    package init(budget: StoreBytes, encryptedHistory: EncryptedHistoryRetention) {
        self.budget = budget.value > 0 ? budget : StoreBytes(clamping: 1)
        self.encryptedHistory = encryptedHistory
    }
}
