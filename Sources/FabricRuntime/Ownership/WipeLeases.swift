package import FabricAccount
package import FabricCore
package import FabricStore
internal import Synchronization

/// The logout journal's wipe lease as the coordinator hands it out (EI 1.11, PN 1.3.2): either the lock this
/// process's own runtime held when it tore down (moved, never opened twice, F1), or a lease the coordinator acquired
/// after asking any other holder to yield. Holding it proves that no owner, and so no reconciler, of the account
/// exists in any process; the journal releases it exactly once after the directory left its place.
package final class CoordinatorWipeLease: WipeLease {
    /// The account the lease covers.
    package let account: AccountKey
    /// What is held.
    private let holding: Mutex<WipeHolding>

    /// A lease over a lock this process's runtime kept for the wipe.
    package init(account: AccountKey, retained: RetainedOwnerLock) {
        self.account = account
        holding = Mutex(.retained(retained))
    }

    /// A lease over an acquisition.
    package init(account: AccountKey, lease: LeaseHolder) {
        self.account = account
        holding = Mutex(.acquired(lease))
    }

    /// How the lease was obtained (diagnostics and tests).
    package var origin: WipeLeaseOrigin {
        holding.withLock { holding in
            switch holding {
            case .retained: .ownLockHandedOver
            case .acquired: .acquired
            case .released: .released
            }
        }
    }

    /// Releases the lock once.
    package func release() async {
        let held = holding.withLock { holding -> WipeHolding in
            let current = holding
            holding = .released
            return current
        }
        switch held {
        case .retained(let lock): lock.release()
        case .acquired(let lease): lease.release()
        case .released: break
        }
    }
}

/// How a wipe lease was obtained.
package enum WipeLeaseOrigin: Sendable, Equatable {
    /// This process owned the account: its runtime tore down and handed over the held lock (no second open).
    case ownLockHandedOver
    /// The coordinator acquired the lock after any other holder yielded.
    case acquired
    /// Released already.
    case released
}

/// An acquired lease kept in a reference, so it can cross task boundaries (a lease itself is not copyable) and be
/// released exactly once, or taken by the one consumer that builds a writer from it.
package final class LeaseHolder: Sendable {
    /// The lease until taken or released.
    private let lease: Mutex<OwnershipLease?>
    /// The generation it wrote.
    package let generation: OwnershipGeneration

    /// A holder of `lease`.
    package init(_ lease: consuming OwnershipLease) {
        generation = lease.generation
        self.lease = Mutex(Optional(lease))
    }

    /// Takes the lease out; absent when it was taken or released already.
    package func take() -> OwnershipLease? {
        lease.withLock { $0.take() }
    }

    /// Releases the lock unless the lease was taken.
    package func release() {
        let taken = lease.withLock { $0.take() }
        _ = consume taken
    }
}

/// What a wipe lease holds.
private enum WipeHolding: Sendable {
    /// A lock this process's runtime kept.
    case retained(RetainedOwnerLock)
    /// An acquisition.
    case acquired(LeaseHolder)
    /// Nothing any more.
    case released
}
