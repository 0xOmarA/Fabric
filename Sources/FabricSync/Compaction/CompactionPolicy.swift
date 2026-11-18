package import FabricStore

/// The fixed rules of bounded growth (DC 16) that are not user settings: how much of a room always stays, which rooms
/// eviction may touch, when the job runs again, and how much one chunk deletes.
///
/// Production uses `standard`; the host's `evict` line (PN 4.3) and tests lower the numbers so a small store shows
/// the same behaviour. The store budget itself is the user's setting (`StorageSettings`), which a policy may
/// replace (`BudgetSource.fixed`) for the same reason.
///
/// ```swift
/// let job = CompactionJob(account: me, participants: participants, clock: clock, policy: .standard, checkpointer: wal)
/// ```
package struct CompactionPolicy: Sendable, Equatable {
    /// The newest events of a room's main sequence that are never evicted.
    package let keptNewestEvents: Int
    /// Which rooms eviction may touch.
    package let evictableRooms: EvictableRooms
    /// Where the budget comes from.
    package let budget: BudgetSource
    /// Commits after which a run starts whatever the store's size.
    package let periodCommits: Int64
    /// Events one eviction chunk removes at most, unless its first page alone holds more (a page is never split).
    package let eventsPerChunk: Int
    /// Rows one pruning or forgotten-room chunk deletes at most.
    package let rowsPerChunk: Int
    /// Commits after which a negative `event_fetch` row is pruned.
    package let negativeFetchCommits: Int64
    /// How far past the budget in force, in percent of it, the store may grow while participants wait for an event to
    /// be kept elsewhere (`EvictionParticipant.waitsInPlace`: the search file's record of a message); past it, eviction
    /// takes those events anyway, so no wait can hold the store's growth back for ever (DC 16, bounded growth).
    package let waitAllowancePercent: Int

    /// DC 16: 5,000 events, rooms not opened for 30 days, the stored budget, a run every 20,000 commits.
    package static let standard = CompactionPolicy(
        keptNewestEvents: 5_000, evictableRooms: .notOpenedWithin(.seconds(30 * 86_400)), budget: .stored, periodCommits: 20_000,
        eventsPerChunk: 200, rowsPerChunk: 500, negativeFetchCommits: 100_000, waitAllowancePercent: 25)

    /// A policy from its parts; counts below one are raised to one, so every chunk can make progress.
    package init(
        keptNewestEvents: Int, evictableRooms: EvictableRooms, budget: BudgetSource, periodCommits: Int64, eventsPerChunk: Int,
        rowsPerChunk: Int, negativeFetchCommits: Int64, waitAllowancePercent: Int = 25
    ) {
        self.keptNewestEvents = max(keptNewestEvents, 1)
        self.evictableRooms = evictableRooms
        self.budget = budget
        self.periodCommits = max(periodCommits, 1)
        self.eventsPerChunk = max(eventsPerChunk, 1)
        self.rowsPerChunk = max(rowsPerChunk, 1)
        self.negativeFetchCommits = max(negativeFetchCommits, 1)
        self.waitAllowancePercent = max(waitAllowancePercent, 0)
    }

    /// Whether `live` is still within the allowance past `budget` that waiting participants may use.
    package func honoursWaits(live: StoreBytes, budget: StoreBytes) -> Bool {
        let allowance = budget.value.multipliedReportingOverflow(by: Int64(waitAllowancePercent))
        guard !allowance.overflow else {
            return true
        }
        let ceiling = budget.value.addingReportingOverflow(allowance.partialValue / 100)
        return ceiling.overflow || live.value <= ceiling.partialValue
    }

    /// The same policy with another budget source, kept rows and evictable rooms (the host's `evict` line).
    package func lowered(keptNewestEvents: Int, evictableRooms: EvictableRooms, budget: BudgetSource) -> CompactionPolicy {
        CompactionPolicy(
            keptNewestEvents: keptNewestEvents, evictableRooms: evictableRooms, budget: budget, periodCommits: periodCommits,
            eventsPerChunk: eventsPerChunk, rowsPerChunk: rowsPerChunk, negativeFetchCommits: negativeFetchCommits,
            waitAllowancePercent: waitAllowancePercent)
    }
}

/// Which rooms eviction may touch (DC 16 "rooms not opened for 30 days").
package enum EvictableRooms: Sendable, Equatable {
    /// Rooms whose newest opening is older than this, and rooms never opened.
    case notOpenedWithin(Duration)
    /// Every room, opened or not (tests and the host's `evict` line).
    case every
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

    /// Whether `self` has grown at least 5% past `reached` (DC 16: the budget trigger fires again only then).
    func hasGrownPastRetriggerSize(of reached: StoreBytes) -> Bool {
        let (limit, overflow) = reached.value.addingReportingOverflow(reached.value / 20)
        return !overflow && value >= limit
    }
}

/// Why a store size could not be made.
package enum StoreBytesError: Error, Sendable, Equatable {
    /// The count was negative.
    case negative(Int64)
}

/// The user's storage settings of one account (DC 16): the store budget and "Keep all encrypted history on this Mac".
package struct StorageSettings: Sendable, Equatable {
    /// The budget eviction keeps the store under.
    package let budget: StoreBytes
    /// Whether encrypted rooms are evictable.
    package let encryptedHistory: EncryptedHistoryRetention

    /// 4 GB, encrypted history evictable (attack R1-P13).
    package static let defaults = StorageSettings(budget: .defaultBudget, encryptedHistory: .evictable)

    /// Settings from their parts; a zero budget is raised to one byte, which the table's `CHECK` requires.
    package init(budget: StoreBytes, encryptedHistory: EncryptedHistoryRetention) {
        self.budget = budget.value > 0 ? budget : StoreBytes(clamping: 1)
        self.encryptedHistory = encryptedHistory
    }
}
