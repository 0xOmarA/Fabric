internal import FabricCore
internal import FabricStore
internal import FabricWork

/// Brings a session's share rows in line with the current plan (EI 1.17 to 1.19).
///
/// First the rotation test: a device that may hold the key (pending, encrypted or sent) and no longer qualifies
/// (it left, was deleted, had its keys changed, or the policy now excludes it) means the session must rotate,
/// and so does a verification send on a session that withheld its key from a device verification must reach,
/// because widening a session for one purpose would hand its later messages to that device. Otherwise the rows
/// are completed: new devices get pending shares from the session's next index (or the recorded index of a
/// deferred recipient whose list arrived), excluded devices get withheld shares, devices the policy now allows
/// get pending shares from the index they were first refused at (EI 1.18), a share whose to-device intent failed or was cancelled is pending
/// again, a device whose `m.no_olm` share now has a session is pending again, and users whose list never arrived
/// become deferred recipients. An owed share, pending or after `m.no_olm`, is checked against the plan as it stands
/// now each time: one whose device the plan now refuses is withheld with today's code, and one whose device is no
/// longer planned (its owner left, or it was removed) goes. A replaced session's late share has no rotation test
/// before it, so this is what keeps a key decided earlier from a device refused now.
///
/// ```swift
/// if case .rotate(let reason) = ShareReconciler.rotation(rows: rows, plan: plan, purpose: purpose) { ... }
/// let added = try ShareReconciler.reconcile(context, plan: plan, rows: rows, deferred: deferred, in: &txn)
/// ```
enum ShareReconciler {
    /// Whether `rows` force a rotation under `plan` for `purpose`.
    static func rotation(rows: [KeyShareRow], plan: SharePlan, purpose: SendPurpose) -> RecipientRotation {
        for row in rows where row.progress.mayHoldKey {
            guard case .share = plan.device(row.device, of: row.user)?.verdict else {
                return .rotate(.recipientNoLongerQualifies)
            }
        }
        guard case .verification = purpose else {
            return .keep
        }
        for row in rows {
            if case .withheld = row.progress, case .share = plan.device(row.device, of: row.user)?.verdict {
                return .rotate(.verificationNeedsAnotherSession)
            }
        }
        return .keep
    }

    /// Completes the rows of `context`'s session; returns the users that just became deferred recipients.
    static func reconcile(
        _ context: ShareContext, plan: SharePlan, rows: [KeyShareRow], deferred: [DeferredRecipient],
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> [UserNamed] {
        let awaitingLists = Set(plan.deferred.map(\.nid))
        var entitlement: [UserNid: UInt32] = [:]
        for recipient in deferred {
            guard plan.users.contains(recipient.user) else {
                try DeferredRecipientStore.delete(user: recipient.user, session: context.session, room: context.room, in: &txn)
                continue
            }
            entitlement[recipient.user] = recipient.fromIndex
            if !awaitingLists.contains(recipient.user) {
                try DeferredRecipientStore.delete(user: recipient.user, session: context.session, room: context.room, in: &txn)
            }
        }
        try completeExisting(context, plan: plan, rows: rows, in: &txn)
        try addMissing(context, plan: plan, rows: rows, entitlement: entitlement, in: &txn)
        let covered = Set(deferred.map(\.user))
        var added: [UserNamed] = []
        for user in plan.deferred where !covered.contains(user.nid) {
            try DeferredRecipientStore.insert(
                DeferredRecipient(user: user.nid, fromIndex: context.nextIndex), session: context.session, room: context.room, in: &txn)
            added.append(user)
        }
        return added
    }

    /// Updates rows whose device's verdict, intent or Olm session changed.
    private static func completeExisting(
        _ context: ShareContext, plan: SharePlan, rows: [KeyShareRow], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        for row in rows {
            let planned = plan.device(row.device, of: row.user)
            switch (row.progress, planned?.verdict) {
            case (.withheld, .some(.share)):
                // From the first message it was refused, not the next one, while the session is at most a week old: a
                // device verified or let in later reads what was sent to the room since it was a recipient, never more
                // than the last seven days (EI 1.18).
                try KeyShareStore.update(
                    KeyShareRow(user: row.user, device: row.device, progress: .pending, fromIndex: context.lateShareStart(refusedAt: row.fromIndex)),
                    session: context.session, room: context.room, in: &txn)
            case (.withheldRetrying, .some(.withhold(let code))):
                try KeyShareStore.update(row.with(.withheld(code, notice: .notQueued)), session: context.session, room: context.room, in: &txn)
            case (.withheldRetrying, .none):
                try KeyShareStore.delete(user: row.user, device: row.device, session: context.session, room: context.room, in: &txn)
            case (.withheldRetrying, .some(.share)):
                if let planned, try !OlmSessionStore.sessions(with: planned.device.curve25519, in: txn).isEmpty {
                    try KeyShareStore.update(row.with(.pending), session: context.session, room: context.room, in: &txn)
                }
            case (.encrypted(let batch), _):
                if try !delivering(batch, in: txn) {
                    try KeyShareStore.update(row.with(.pending), session: context.session, room: context.room, in: &txn)
                }
            case (.pending, .some(.withhold(let code))):
                try KeyShareStore.update(row.with(.withheld(code, notice: .notQueued)), session: context.session, room: context.room, in: &txn)
            case (.pending, .none):
                try KeyShareStore.delete(user: row.user, device: row.device, session: context.session, room: context.room, in: &txn)
            case (.pending, .some(.share)), (.sent, _), (.withheld, _):
                break
            }
        }
    }

    /// Inserts shares for planned devices that have none.
    private static func addMissing(
        _ context: ShareContext, plan: SharePlan, rows: [KeyShareRow], entitlement: [UserNid: UInt32],
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let existing = Set(rows.map { DeviceKey(user: $0.user, device: $0.device) })
        for planned in plan.devices where !existing.contains(DeviceKey(user: planned.user.nid, device: planned.device.id)) {
            let progress: ShareProgress =
                switch planned.verdict {
                case .share: .pending
                case .withhold(let code): .withheld(code, notice: .notQueued)
                }
            try KeyShareStore.insert(
                KeyShareRow(
                    user: planned.user.nid, device: planned.device.id, progress: progress,
                    fromIndex: entitlement[planned.user.nid] ?? context.nextIndex),
                session: context.session, room: context.room, in: &txn)
        }
    }

    /// Whether the to-device intent `batch` may still deliver its shares: it exists and has not failed or been
    /// cancelled. A missing intent was cancelled (a succeeded one marked its shares sent in its own transaction).
    static func delivering(_ batch: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        switch try IntentRecords.header(of: batch, in: txn) {
        case .noRow:
            return false
        case .found(let header):
            switch header.state {
            case .pending, .awaitingObservation, .parked, .succeeded: return true
            case .failed, .cancelled: return false
            }
        }
    }
}

/// The session a reconciliation works on.
struct ShareContext: Sendable {
    /// The room.
    let room: RoomId
    /// The session ID.
    let session: MegolmSessionId
    /// The index the next message will use: new devices are entitled from it.
    let nextIndex: UInt32
    /// Whether a device refused as unverified that qualifies now gets the session from the first message it was refused:
    /// only while the session was created within `ShareContext.reach` on the homeserver's clock, so the messages a
    /// widened choice opens are never older than that (`reaches(createdAt:now:)`).
    let reachesBack: Bool

    /// How far back a refused device that qualifies later reads: seven days, the most the choice's words promise.
    static let reach: Int64 = 604_800_000

    /// Whether a session created at `createdAt` is within `reach` of `now`; an unknown time reaches nothing back.
    static func reaches(createdAt: ServerInstant, now: Knowledge<ServerInstant>) -> Bool {
        guard case .known(let now) = now else {
            return false
        }
        return now.milliseconds - createdAt.milliseconds <= reach
    }

    /// The first index of a late share to a device refused from `refusedAt`: that index while the session reaches back,
    /// else the next message's.
    func lateShareStart(refusedAt: UInt32) -> UInt32 {
        reachesBack ? refusedAt : nextIndex
    }
}

/// Whether a session's recipients still allow it.
enum RecipientRotation: Sendable, Equatable {
    /// The session may be kept.
    case keep
    /// The session must be replaced.
    case rotate(RotationTrigger)
}

/// One share's device as a set key.
private struct DeviceKey: Hashable {
    /// The owner.
    let user: UserNid
    /// The device.
    let device: DeviceId
}
