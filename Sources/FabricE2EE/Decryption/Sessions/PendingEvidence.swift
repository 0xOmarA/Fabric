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
/// noted in `job_mark` under `e2ee.pendingEvidence` (bookkeeping no drain runs: the marks are the index of
/// pending sessions, so the upgrade costs the number of pending sessions instead of a scan of every session).
/// When a `/keys/query` result for the owner is applied, the recording transaction upgrades every noted session
/// of the listed users whose device now matches (same owner, identity key and signing key): the provenance and
/// the recorded senders become `device(id, ...)`, marking `trust` for the owner so readers re-compute
/// authenticity, and the note goes. A device that still does not match keeps the note for a later list. One
/// application reads at most `notesPerApplication` notes, of every owner, so the work stays bounded; notes beyond
/// it wait for a later list.
///
/// ```swift
/// try PendingEvidence.note(session, in: &txn)                              // at delivery
/// let upgraded = try PendingEvidence.listsArrived(for: users, in: &txn)  // in the query's recording transaction
/// ```
package enum PendingEvidence {
    /// The `job_mark` job the notes are filed under.
    static let job = JobName("e2ee.pendingEvidence")
    /// The most notes one list application reads.
    static let notesPerApplication = 4_096

    /// Notes that `session` holds pending evidence.
    static func note(_ session: FabricCore.MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: job, item: Array(session.rawValue.utf8), priority: MarkPriority(0), in: &txn)
    }

    /// Upgrades the pending evidence of the noted sessions owned by `users`, whose device lists were just
    /// applied; returns how many sessions were upgraded.
    package static func listsArrived(for users: [UserNid: UserId], in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        guard !users.isEmpty else {
            return 0
        }
        var upgraded = 0
        for mark in try JobMarks.next(job: job, limit: notesPerApplication, in: txn) {
            guard let text = try? FabricCore.MegolmSessionId(String(decoding: mark.item, as: UTF8.self)), let id = CryptoSessionID(text),
                case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn)
            else {
                try JobMarks.remove(job: job, item: mark.item, in: &txn)
                continue
            }
            guard let owner = users[stored.sender.user],
                case .device(let device, let curve, let ed) = try SenderVerdict.evidence(of: stored.sender, in: txn)
            else {
                continue
            }
            let resolved = SenderEvidence.device(device, curve25519: curve, ed25519: ed)
            if case .direct(.pendingDevice) = try SessionProvenance(stored: stored.provenance) {
                try SessionAuthenticity.upgrade(id.crypto, to: .direct(resolved), owner: stored.sender.user, in: &txn)
            }
            for row in try DecryptedEventStore.senders(of: text, in: txn) {
                guard case .pendingDevice = row.sender.evidence else {
                    continue
                }
                try DecryptedEventStore.setSender(
                    RecordedSender(evidence: resolved, binding: row.sender.binding), of: row.event, owner: owner, in: &txn)
            }
            try JobMarks.remove(job: job, item: mark.item, in: &txn)
            upgraded += 1
        }
        if upgraded > 0 {
            Log.crypto.info("pending sender evidence upgraded for \(upgraded, privacy: .public) sessions")
        }
        return upgraded
    }
}
