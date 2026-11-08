package import FabricSync

/// How many of the ledger's rows that are kept by count rather than by event the store keeps (PN 1.7.1, DC 16 "Store
/// budget", CR-W7-19, CR-W7-21): the history records of each kind (`notify_history`) and the suppressed-ring rows
/// (`notify_ring_ignored`). Both outlive their events, so eviction alone would never shrink them.
///
/// Two bounds apply. `notify.prune` keeps at most `counted` at any budget, so the rows stay bounded between compaction
/// runs. The compaction job's pruning phase trims them to `under(budget)` of the budget in force, one record of each
/// kind per 800,000 bytes and one suppressed ring per 2,000,000 bytes: at the default 4 GB the two bounds agree (5,000
/// and 2,000, under 0.1% of the budget), and a smaller budget keeps proportionally fewer, so the store's residue
/// scales with the budget as its events do (a thousandth of the budget keeps a thousandth of the rows).
///
/// ```swift
/// let retention = LedgerRetention.under(budget)
/// ```
package struct LedgerRetention: Sendable, Equatable {
    /// History records of each kind kept.
    package let recordsPerKind: Int64
    /// Suppressed-ring rows kept.
    package let ignoredRings: Int64

    /// The counts `notify.prune` keeps, those of the default budget.
    package static let counted = LedgerRetention(recordsPerKind: 5_000, ignoredRings: 2_000)

    /// Budget bytes that pay for one history record of each kind.
    private static let bytesPerRecord: Int64 = 800_000
    /// Budget bytes that pay for one suppressed-ring row.
    private static let bytesPerIgnoredRing: Int64 = 2_000_000

    /// The counts `budget` pays for, never more than `counted`.
    package static func under(_ budget: StoreBytes) -> LedgerRetention {
        LedgerRetention(
            recordsPerKind: min(counted.recordsPerKind, budget.value / bytesPerRecord),
            ignoredRings: min(counted.ignoredRings, budget.value / bytesPerIgnoredRing))
    }
}
