package import FabricCore
internal import FabricCrypto
package import FabricStore
internal import FabricWork
internal import os

/// Sessions whose sending device was not in the store when they arrived, and the upgrade of their evidence when
/// the owner's device list arrives (EI 1.16 step 4, 1.21, E4; element-web#24682: nothing is dropped for lack of
/// a device list).
///
/// A direct `m.room_key` whose device is not stored yet records `pendingDevice(curve, claimedEd25519)` as its
/// provenance, and events decrypted with such a session record the same pending evidence. Each such session is
/// noted in `job_mark` under a job of its owner, `e2ee.pendingEvidence.<user_nid>` (bookkeeping no drain runs:
/// the marks are the index of pending sessions by owner, so the upgrade reads only the notes of the users just
/// listed, through `job_mark`'s `(job, priority, item)` index, instead of a scan of every session or of every
/// owner's notes). When a `/keys/query` result is applied, the recording transaction upgrades every noted session
/// of each listed user whose device now matches (same owner, identity key and signing key): the provenance and
/// the recorded senders become `device(id, ...)`, marking `trust` for the owner so readers re-compute
/// authenticity, and the note goes. A note whose session is no longer held goes too.
///
/// A device that still does not match (one deleted before it was ever listed, say) keeps its note for a later
/// list, one priority step lower, so notes that keep missing sink behind the fresh ones: notes of users whose
/// lists never arrive never delay anyone else's upgrade, and a user's own stale notes never hide its newer ones.
/// One application reads at most `notesPerApplication` notes per listed user, so the work stays bounded by the
/// users listed; notes beyond it wait for a later list.
///
/// ```swift
/// try PendingEvidence.note(session, owner: sender.user, in: &txn)          // at delivery or decryption
/// let upgraded = try PendingEvidence.listsArrived(for: users, in: &txn)  // in the query's recording transaction
/// ```
package enum PendingEvidence {
    /// The prefix of the per-owner `job_mark` job names; the owner's `user_nid` completes it.
    static let jobPrefix = "e2ee.pendingEvidence."
    /// The most notes one list application reads per listed user.
    static let notesPerApplication = 4_096
    /// The priority of a note that has not yet missed a list.
    static let freshPriority = MarkPriority(0)

    /// The job the notes of `owner`'s sessions are filed under.
    static func job(for owner: UserNid) -> JobName {
        JobName("\(jobPrefix)\(owner.value)")
    }

    /// Notes that `session`, created by a device of `owner`, holds pending evidence; a note that had sunk becomes
    /// fresh again, because the session has just produced new pending evidence.
    static func note(_ session: FabricCore.MegolmSessionId, owner: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: job(for: owner), item: Array(session.rawValue.utf8), priority: freshPriority, in: &txn)
    }

    /// Upgrades the pending evidence of the noted sessions owned by `users`, whose device lists were just
    /// applied; returns how many sessions were upgraded.
    package static func listsArrived(for users: [UserNid: UserId], in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        try listsArrived(for: users, notesPerUser: notesPerApplication, in: &txn)
    }

    /// `listsArrived(for:in:)` reading at most `limit` notes per listed user, so the tests of the bound can
    /// exercise it without thousands of sessions.
    static func listsArrived(for users: [UserNid: UserId], notesPerUser limit: Int, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Int
    {
        var upgraded = 0
        for (nid, user) in users.sorted(by: { $0.key < $1.key }) {
            upgraded += try upgradeNotes(of: ListedOwner(nid: nid, user: user), limit: limit, in: &txn)
        }
        if upgraded > 0 {
            Log.crypto.info("pending sender evidence upgraded for \(upgraded, privacy: .public) sessions")
        }
        return upgraded
    }

    /// Resolves the most urgent notes of `owner`, at most `limit`; returns how many were upgraded.
    private static func upgradeNotes(of owner: ListedOwner, limit: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let job = job(for: owner.nid)
        var upgraded = 0
        for mark in try JobMarks.next(job: job, limit: limit, in: txn) {
            switch try resolve(mark, of: owner, in: &txn) {
            case .upgraded:
                try JobMarks.remove(job: job, item: mark.item, in: &txn)
                upgraded += 1
            case .gone:
                try JobMarks.remove(job: job, item: mark.item, in: &txn)
            case .stillPending:
                try JobMarks.remove(job: job, item: mark.item, in: &txn)
                try JobMarks.add(job: job, item: mark.item, priority: sunk(mark.priority), in: &txn)
            }
        }
        return upgraded
    }

    /// Upgrades the session `mark` names when `owner`'s list now holds its device.
    private static func resolve(_ mark: JobMark, of owner: ListedOwner, in txn: inout WriteTransaction) throws(StoreFailure)
        -> NoteResolution
    {
        guard let text = try? FabricCore.MegolmSessionId(String(decoding: mark.item, as: UTF8.self)), let id = CryptoSessionID(text),
            case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn), stored.sender.user == owner.nid
        else {
            return .gone
        }
        guard case .device(let device, let curve, let ed) = try SenderVerdict.evidence(of: stored.sender, in: txn) else {
            return .stillPending
        }
        let resolved = SenderEvidence.device(device, curve25519: curve, ed25519: ed)
        if case .direct(.pendingDevice) = try SessionProvenance(stored: stored.provenance) {
            try SessionAuthenticity.upgrade(id.crypto, to: .direct(resolved), owner: owner.nid, in: &txn)
        }
        for row in try DecryptedEventStore.senders(of: text, in: txn) {
            guard case .pendingDevice = row.sender.evidence else {
                continue
            }
            try DecryptedEventStore.setSender(
                RecordedSender(evidence: resolved, binding: row.sender.binding), of: row.event, owner: owner.user, in: &txn)
        }
        return .upgraded
    }

    /// The priority one step behind `priority`, saturating at the least urgent value.
    private static func sunk(_ priority: MarkPriority) -> MarkPriority {
        MarkPriority(min(priority.value, Int64.max - 1) + 1)
    }
}

/// A user whose device list was just applied, by integer and by ID: the integer names the job its notes are
/// filed under, the ID scopes the `trust` change of the decrypted events it upgrades.
private struct ListedOwner {
    /// `user_nid`.
    let nid: UserNid
    /// The user ID.
    let user: UserId
}

/// What one list application did with one note.
private enum NoteResolution {
    /// The session's device is now listed: its evidence names the device and the note goes.
    case upgraded
    /// The session is no longer held, or belongs to another owner: the note can never resolve and goes.
    case gone
    /// The owner's list does not hold the session's device: the note stays, one priority step lower.
    case stillPending
}
