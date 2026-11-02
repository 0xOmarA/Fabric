package import FabricCore
package import FabricStore

/// The notification pipeline's debug crash points (PN 4.3; backbone 11): the places where a crash test kills the
/// owner to check that the next owner presents each decision exactly once (PN-S4), finishes a notification gap
/// (PN-S7), repeats a logout's removal (PN-S41) or stops retrying a catch-up that kills every process instance
/// (PN-S59). In process a crash world's `halt` rule kills the owner's incarnation there (docs/TESTING.md rule 5,
/// CR-W13-65); a spawned `FabricHost` is killed through `crashAt` or `FABRIC_CRASH_POINTS`. Release builds never
/// act on rules.
///
/// | Point | Reached |
/// |-------|---------|
/// | `notify.everyCatchUpApply` | in every ledger transaction of a catch-up segment (one that opens or continues an episode), before its decisions; a rule armed through the environment fires in every process instance started with it |
/// | `notify.afterGapWorkBeforeFill` | when a gap-fill intent reads the committed work row that assigns it a gap, before its page is requested |
/// | `notify.afterDecisionBeforeAdd` | in a reconciler pass whose store snapshot holds committed rows to add, before the first add |
/// | `notify.afterAddBeforeRecord(k)` | after add `k` of a pass, before the pass records it |
/// | `notify.afterRemoveBeforePassEnd` | after a pass's removals, before its adds and record |
/// | `notify.midLastPass` | after the first add of a yielding owner's last pass, before its record |
/// | `notify.afterNotificationWipeBeforeDelete` | after the logout wipe removed the account's notifications, before the journal deletes the directory |
///
/// A `fail` rule is the single-process stand-in for the kill: each caller documents what it does instead.
package enum NotifyCrashPoints {
    /// In a catch-up segment's ledger transaction.
    package static let everyCatchUpApply = CrashPoint("notify.everyCatchUpApply")
    /// After the gap work is committed, before the fill's page.
    package static let afterGapWorkBeforeFill = CrashPoint("notify.afterGapWorkBeforeFill")
    /// After the decision is committed, before the reconciler adds it.
    package static let afterDecisionBeforeAdd = CrashPoint("notify.afterDecisionBeforeAdd")
    /// After a pass's removals.
    package static let afterRemoveBeforePassEnd = CrashPoint("notify.afterRemoveBeforePassEnd")
    /// In the yielding owner's last pass.
    package static let midLastPass = CrashPoint("notify.midLastPass")
    /// After the logout wipe's removal, before the directory's deletion.
    package static let afterNotificationWipeBeforeDelete = CrashPoint("notify.afterNotificationWipeBeforeDelete")

    /// After add `index` of a pass, before its record.
    package static func afterAddBeforeRecord(_ index: Int) -> CrashPoint {
        CrashPoint("notify.afterAddBeforeRecord", index: index)
    }

    /// Reaches `point` inside store work: an armed `terminate` rule kills the process, an armed `fail` rule throws
    /// `injected(point)`, which rolls back the transaction or fails the read the point is in.
    static func reach(_ point: CrashPoint) throws(StoreFailure) {
        if case .fail = point.reach() {
            throw injected(point)
        }
    }

    /// The injected failure of an armed `fail` rule: a `storeInvariant` constraint naming the point.
    package static func injected(_ point: CrashPoint) -> StoreFailure {
        .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }
}
