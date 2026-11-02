package import FabricCore
package import FabricStore

/// Hands the logout journal's `wipingLocal` step the account's exclusive lease (EI 1.11, 5.1; PN 1.3.2).
///
/// Declared here, implemented by PN's `OwnershipCoordinator.acquireForWipe` in FabricRuntime (W9.1): the wipe
/// never opens `owner.lock` itself, because a second open in a process that already holds the lock conflicts
/// with that process's own descriptor (backbone F1). When this process still owns the account (it has not yet
/// handled the `stoppingOwners` signal), the coordinator tears its runtime down with `YieldReason.loggingOut`
/// and hands the held lock over instead of releasing it; otherwise it takes the lock, first asking any other
/// holder to yield. Holding the lease proves that no owner, and so no reconciler, of the account exists in any
/// process (attack R2-INTEGRITY-13): only then are notifications removed and files deleted.
///
/// ```swift
/// let lease = try await leases.acquireForWipe(account)
/// await notifications.removeDelivered(account: account)
/// try LocalWipe(paths: paths).retireDirectory(of: account, consent: consent)
/// await lease.release()
/// ```
package protocol WipeLeaseProvider: Sendable {
    /// Returns `account`'s lease once no owner of it remains in any process.
    func acquireForWipe(_ account: AccountKey) async throws(WipeLeaseFailure) -> any WipeLease
}

/// The account's exclusive lease while the wipe runs under it.
///
/// The journal releases it exactly once, after the account directory has left its place, whether the sub-steps
/// under it succeeded or not; a process that dies while holding it releases it with its descriptors.
package protocol WipeLease: Sendable {
    /// The account the lease covers.
    var account: AccountKey { get }
    /// Releases the lock.
    func release() async
}

/// Why the lease could not be obtained now; the step stays where it is and the journal tries again on its next
/// pass, except after `alreadyWiped`, which leaves nothing to lease.
package enum WipeLeaseFailure: Error, Sendable, Equatable {
    /// The calling task was cancelled while waiting for the lock.
    case cancelled
    /// The account directory is no longer at its path: another process's journal moved it to its tombstone, before
    /// the lock was opened or while this process waited for it. Nothing was created or held, and no owner of the
    /// account can exist any more.
    case alreadyWiped
    /// The lock file or the store could not be opened or locked.
    case store(StoreFailure)
}
