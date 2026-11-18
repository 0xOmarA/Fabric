internal import FabricCore
package import FabricStore
internal import Synchronization

/// The commit at which this process last confirmed the user's own backup toggle: an identity operation's `m.key_backup`
/// patch, read back from the server and recorded as the local preference (`PatchSteps`, EI 1.27). A sync answer whose
/// request was issued before that commit may carry the document as it was before the write, and must not turn the
/// toggle back for one sync (the audit's S-6); a request issued after it reads the server as it is since the write, so
/// its value, another device's later toggle included, applies (`BackupPreferences.apply`).
///
/// Memory is enough, and no store version is needed: only a sync request this process issued before the confirmation
/// can carry a value older than the toggle. A relaunch, or ownership moving to the other process, ends every request in
/// flight, and the first sync of the new owner reads the server as it is after the write. A transaction that records a
/// confirmation and then rolls back leaves a mark that only holds back answers to requests issued before it, which the
/// operation's next confirmation would mark again.
///
/// ```swift
/// try toggles.record(in: txn)                                   // the transaction that confirms the flag
/// if toggles.predatesConfirmation(issuedAt: batch.issuedAtCommit) { ... }   // a sync answer about to apply
/// ```
package final class BackupToggleConfirmations: Sendable {
    /// The commit of the last confirmation, nil before any in this process.
    private let confirmed = Mutex<Int64?>(nil)

    /// No confirmation yet.
    package init() {}

    /// Records that `txn` confirms the user's toggle: its own commit, the store's last plus one.
    package func record(in txn: borrowing WriteTransaction) throws(StoreFailure) {
        let commit = try txn.storeMeta().commitSeq.value &+ 1
        confirmed.withLock { last in last = max(last ?? commit, commit) }
    }

    /// Whether a sync request issued when the store's last commit was `issued` started before the last confirmation.
    package func predatesConfirmation(issuedAt issued: CommitSeq) -> Bool {
        confirmed.withLock { last in last.map { issued.value < $0 } ?? false }
    }
}
