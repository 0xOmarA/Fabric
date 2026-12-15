package import FabricStore
package import FabricSync

/// FabricNotify's implementation of DC's `GapFillWorkSource` (PN 1.7.7 rule 1, DC 7.4): the gap and priority the
/// work row carrying the intent's own ID names now, or `.ended` when no row carries it, so a gap ID changed by
/// coalescing is followed, never stale (attack R3-INTEGRITY-04).
package struct LedgerGapFillWorkSource: GapFillWorkSource {
    /// The source.
    package init() {}

    /// The work row whose `intent_id` is `intent`. An assignment reaches `notify.afterGapWorkBeforeFill` (PN 4.3,
    /// PN-S7): the work is committed and the page it asks for is not yet requested; an armed `fail` rule fails the
    /// read, so the intent retries its page as after any transient store failure.
    package func assignment(for intent: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GapFillAssignment {
        guard let row = try snapshot.query(GapWorkByIntentQuery.byIntent, intent.bytes).first else {
            return .ended
        }
        try NotifyCrashPoints.reach(NotifyCrashPoints.afterGapWorkBeforeFill)
        let batch = GapContinuation.batch(priority: row.priority, pagesDone: row.pagesDone)
        return .assigned(gap: row.gap, priority: row.priority, batch: batch)
    }

    /// Every work row's intent, most urgent `priority` first, then the older gap's work (smaller `origin_commit`),
    /// then by intent ID, so the engine starts gap fills in PN 1.7.7's priority order (PN-S48, DC 7.4).
    package func fillOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IntentID] {
        try snapshot.query(GapWorkOrderQuery.byUrgency, NoBindings()).map(\.intent)
    }

    /// A queued notification fill will already read this gap. The other gaps in its room may
    /// still need to be fetched by search.
    package static func scheduledGaps(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<GapID> {
        Set(try snapshot.query(ScheduledGaps.all, NoBindings()).map(\.gap))
    }
}
