internal import FabricCore
package import FabricE2EE
package import FabricStore

/// The alert sources of the notification ledger (PN 1.7.3 "Other sources"): a `verificationRequest` alert for each
/// verification flow another device or user asked this device for and the user has not answered, and a
/// `responseNotSent` alert for each intent imported from a notification response (`CommandOrigin
/// .notificationResponse`) that parked or failed on a room or call lane; each withdrawn by its rule.
///
/// Why a projection of its own, beside `NotificationLedger` (design change recorded in backbone 10.6): the sources
/// are committed rows of lower layers (EI's `verification_flow`, FabricWork's `intent`), which cannot call PN, so
/// the alerts are derived in the transaction that commits the source, from its `trust` and `outgoing` marks
/// (EI marks `trust` at the own user on every flow write, FabricWork marks `outgoing` at the lane's room on every
/// visible change of an intent). It runs at the ledger's `crossRoom` stage, registered after `NotificationLedger`,
/// and writes the same `notify_alert` and `notify_presented` rows through the ledger's own pass, so the decision
/// counter, identifiers, generations and prune rules are the ledger's.
///
/// How: every run reconciles the alert rows of the marked kinds with the sources as committed (`AlertPlan`):
///
/// | Kind | Raised when | Withdrawn when |
/// |------|-------------|----------------|
/// | `verificationRequest` | the flow is `requested`, this device is its responder, its `expiresAt` has not passed on the homeserver clock, and the flow has no alert row yet (one flow, one notification) | the flow leaves `requested` or its `expiresAt` passed (the ledger's `notify.deadlinesDue` also withdraws it at `expiresAt`, whether or not EI has committed the timeout) |
/// | `responseNotSent` | the intent is parked, or failed for a reason other than `cancelled`, and its alert row is absent or withdrawn (a second park after a retry is a new generation) | the intent is no longer parked or failed: it succeeded (its row is deleted or kept as succeeded), was cancelled (deleted), or went back to pending after the user's retry |
///
/// A dismissed alert stays dismissed while its source lasts. Because the alerts are a function of committed rows and
/// the journal (alert rows), `rebuild(.account)` is the same reconciliation and `digest` the key set it leaves shown,
/// so the audit (BB-A9) compares the shown alerts with that set.
///
/// ```swift
/// let ledger = NotificationLedger(configuration: configuration)
/// let registry = try ProjectionRegistry([relations, summary, counts, calls, ledger,
///                                        NotificationAlertSources(ledger: ledger, device: own)])
/// ```
package struct NotificationAlertSources: Projection {
    /// `NotificationAlertSources`.
    package static let name = ProjectionName("NotificationAlertSources")
    /// Cross-room, beside the ledger.
    package static let stage = ProjectionStage.crossRoom
    /// Verification flows mark `trust`; intents mark `outgoing`.
    package static let inputs: Set<InputKind> = [.trust, .outgoing]
    /// Notification ledger operations, as the ledger's own.
    package static let output = InputKind.notificationLedger
    /// The job name the alert decisions are classified under inside the source's transaction: an alert is never a
    /// placement, so the transaction's sync evidence (episodes, arrival classes) must not apply to it.
    static let decisionJob = JobName("notify.alerts")

    /// The ledger whose configuration (account, homeserver clock, content builder inputs) and memory the alert
    /// decisions use.
    let ledger: NotificationLedger
    /// This device, whose responder flows are read.
    let device: OwnDevice

    /// The alert sources of `ledger`'s account on `device`.
    package init(ledger: NotificationLedger, device: OwnDevice) {
        self.ledger = ledger
        self.device = device
    }

    /// Reconciles the kinds whose sources this transaction marked: verification alerts when `trust` changed at the
    /// own user (or account-wide), reply alerts when any `outgoing` changed.
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var kinds: Set<AlertKind> = []
        if dirty.scopes(of: .trust).contains(where: { $0 == .user(device.user) || $0 == .account }) {
            kinds.insert(.verificationRequest)
        }
        if !dirty.scopes(of: .outgoing).isEmpty {
            kinds.insert(.responseNotSent)
        }
        guard !kinds.isEmpty else {
            return
        }
        try reconcile(kinds, in: &txn)
    }

    /// Repairs the account's alerts: the same reconciliation over both kinds; other scopes hold no alert.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard scope == .account else {
            return
        }
        try reconcile(AlertPlan.sourcedKinds, in: &txn)
    }

    /// The digest of the alert keys a rebuild leaves shown, from the sources and the alert rows in `snapshot`.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard scope == .account else {
            return AlertPlan.digest(of: [])
        }
        let demands = try AlertDemands(device: device, homeserverNow: ledger.configuration.homeserverClock.now, profile: ledger.configuration.profile).read(AlertPlan.sourcedKinds, in: snapshot)
        let rows = try snapshot.query(SourcedAlertsQuery.all, NoBindings())
        return AlertPlan.digest(of: AlertPlan(demands: demands, rows: rows).shownAfter)
    }

    /// The digest of the alert keys shown now in `snapshot`.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard scope == .account else {
            return AlertPlan.digest(of: [])
        }
        return AlertPlan.digest(of: try snapshot.query(SourcedAlertsQuery.all, NoBindings()).filter { $0.state == .shown }.map(\.key))
    }

    /// Reads the sources and the alert rows of `kinds`, and applies the raises and withdrawals they call for through
    /// one ledger pass; a transaction with nothing to change builds no pass.
    private func reconcile(_ kinds: Set<AlertKind>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let demands = try AlertDemands(device: device, homeserverNow: ledger.configuration.homeserverClock.now, profile: ledger.configuration.profile).read(kinds, in: txn)
        let rows = try txn.query(SourcedAlertsQuery.all, NoBindings()).filter { kinds.contains($0.key.kind) }
        let plan = AlertPlan(demands: demands, rows: rows)
        guard !plan.isEmpty else {
            return
        }
        var pass = try LedgerPass(
            configuration: ledger.configuration, memory: ledger.memory, origin: .job(Self.decisionJob, .random()), context: txn.context, in: &txn)
        try pass.apply(plan, in: &txn)
        try pass.finish(in: &txn)
    }
}
