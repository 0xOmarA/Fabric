package import FabricStore
package import FabricSync

/// FabricNotify's implementation of DC's `GapFillWorkSource` (PN 1.7.7 rule 1, DC 7.4): the gap and priority the
/// work row carrying the intent's own ID names now, or `.ended` when no row carries it, so a gap ID changed by
/// coalescing is followed, never stale (attack R3-INTEGRITY-04).
package struct LedgerGapFillWorkSource: GapFillWorkSource {
    /// The source.
    package init() {}

    /// The work row whose `intent_id` is `intent`.
    package func assignment(for intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapFillAssignment {
        guard let row = try snapshot.query(GapWorkByIntentQuery.byIntent, intent.bytes).first else {
            return .ended
        }
        return .assigned(gap: row.gap, priority: row.priority)
    }
}
