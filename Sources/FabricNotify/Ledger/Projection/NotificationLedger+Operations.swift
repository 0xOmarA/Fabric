package import FabricCore
package import FabricStore

/// The ledger's transactions beyond projection runs: its deadlines (`notify.deadlinesDue`, committed by the
/// runtime's `LedgerDeadlines`), alert sources (W8.5), and the reconciler's records of dismissals, rejections and
/// adds (W8.1, PN 1.8.3 step 6), each deciding inside the caller's transaction with the same rules as a batch.
extension NotificationLedger {
    /// The job name of the deadline transactions (PN 1.3.5).
    package static let deadlinesJob = JobName("notify.deadlinesDue")

    /// Applies the due deadlines in the caller's job transaction (PN 1.7.6, 1.9, 1.7.3).
    package func deadlinesDue(_ due: [LedgerDeadline], in txn: inout WriteTransaction) throws(StoreFailure) {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        for deadline in due {
            try pass.deadline(deadline, in: &txn)
        }
        try pass.finish(in: &txn)
    }

    /// Resumes the open rings after an owner change (PN 1.9 "Owner change"): with the homeserver's time from the new
    /// owner's first committed response, a ring with at least 10 s left continues (its remaining time is returned
    /// for the deadline), and any other ring, or one whose end was never known, ends as `expired`.
    package func resumeRings(homeserverNow: Knowledge<ServerInstant>, in txn: inout WriteTransaction) throws(StoreFailure) -> [RingResumption] {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        let resumed = try pass.resumeRings(homeserverNow: homeserverNow, in: &txn)
        try pass.finish(in: &txn)
        return resumed
    }

    /// Presents an alert generation (the alert sources of W8.5 call this in the transaction that commits their
    /// source): a verification request with its expiry, or a failed notification reply naming its room.
    package func raiseAlert(_ key: AlertKey, room: RoomNid?, text: NotificationText, expiresAt: ServerInstant?, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        try pass.raiseAlert(key, room: room, text: text, expiresAt: expiresAt, rule: key.kind == .quarantinedActivity ? .quarantine : .always, in: &txn)
        try pass.finish(in: &txn)
    }

    /// Withdraws an alert's shown generation (its rule ended it: the flow left `requested`, the intent succeeded).
    package func withdrawAlert(_ key: AlertKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        try pass.withdrawAlert(key, in: &txn)
        try pass.finish(in: &txn)
    }

    /// Records dismissals the reconciler learned (PN 1.8.3, 1.7.8): each delivered row becomes `dismissed`; a summary
    /// or alert generation becomes `dismissed`, and a summary's candidates decided after the OS was last given it
    /// (`summary_rev` above its `added_revision`) move to generation + 1, which is presented, so nothing decided in
    /// that window is lost (R3-NOTIFICATIONS-08). Individual candidates are unchanged: still unread, still counted.
    package func recordDismissals(_ identifiers: [NotificationIdentifier], in txn: inout WriteTransaction) throws(StoreFailure) {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        for identifier in identifiers {
            try pass.dismissed(identifier, in: &txn)
        }
        try pass.finish(in: &txn)
    }

    /// Records rejections (PN 1.8.1, 1.8.3): each pending row becomes `rejected`; a rejected summary or alert
    /// generation becomes `withdrawn`, so the next candidate or quarantine starts a new generation.
    package func recordRejections(_ rejections: [PresentedRejection], in txn: inout WriteTransaction) throws(StoreFailure) {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        for rejection in rejections {
            try pass.rejected(rejection, in: &txn)
        }
        try pass.finish(in: &txn)
    }

    /// Records the reconciler's completed add of `revision` by `build`; a newer decision leaves the row pending for
    /// the next pass. Returns whether the record applied.
    package func recordAdded(_ identifier: NotificationIdentifier, revision: Int64, build: [UInt8], in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        var pass = try LedgerPass(configuration: configuration, memory: memory, origin: txn.origin, context: txn.context, in: &txn)
        let recorded = try pass.decisions.recordAdded(identifier, revision: revision, build: build, in: &txn)
        try pass.finish(in: &txn)
        return recorded
    }
}

/// A ledger deadline that came due (PN 1.3.5 `LedgerDeadlines`).
package enum LedgerDeadline: Sendable, Hashable {
    /// The 8 s decryption grace of a live candidate expired.
    case decryptionGrace(room: RoomNid, event: EventNid)
    /// The 30 s context grace of an undetermined candidate, or of a message held for its sender's device list, expired.
    case contextGrace(room: RoomNid, event: EventNid)
    /// The 30 s context grace of a shown placeholder's update held for its sender's device list expired (PN 1.7.6).
    case updateGrace(room: RoomNid, event: EventNid)
    /// A ringing call's 25 s re-alert is due.
    case ringReAlert(room: RoomNid, callId: String)
    /// A ring reached its end.
    case ringEnd(room: RoomNid, callId: String)
    /// A verification alert reached its `expires_at`.
    case alertExpiry(AlertKey)
}

/// A ring that continues after an owner change.
package struct RingResumption: Sendable, Equatable {
    /// The room.
    package let room: RoomNid
    /// The call.
    package let callId: String
    /// The ring time left.
    package let remaining: Duration
}

/// A rejection the reconciler records.
package struct PresentedRejection: Sendable, Equatable {
    /// The identifier.
    package let identifier: NotificationIdentifier
    /// Why.
    package let reason: RejectReason

    /// A rejection from its parts.
    package init(identifier: NotificationIdentifier, reason: RejectReason) {
        self.identifier = identifier
        self.reason = reason
    }
}
