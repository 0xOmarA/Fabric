package import FabricAccount
internal import FabricAPI
package import FabricCore
internal import os

/// Keeps each account's lock in the registry as the process's requests show it (CR-W12-72; DESIGN 3.20.6 "Relaunch"):
/// a refusal with `M_USER_LOCKED` stores the lock with the server's reason, and a proven lift, or a refusal with
/// `M_USER_SUSPENDED` instead, removes it. A suspension is never stored.
///
/// It runs in both roles, as one of the process runtime's helpers, over the process's `RestrictionReports`, so a lock
/// the agent learns while the app is closed is in the registry when the app launches: the app's restriction board
/// starts from it and the account's restriction watch starts locked, so the first request the server answers clears
/// it. A write that fails is logged; the next signal writes again.
///
/// ```swift
/// let signals = environment.restrictions.signals()
/// await StoredLocks(registry: environment.registry).follow(signals)
/// ```
package struct StoredLocks: Sendable {
    /// The registry the locks are kept in.
    private let registry: AccountRegistry

    /// Locks kept in `registry`.
    package init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// Records every signal of `signals`, in order, until the stream ends.
    package func follow(_ signals: TrackedStream<AccountRestrictionSignal>) async {
        for await signal in signals {
            await record(signal)
        }
    }

    /// Stores or removes the lock `signal` speaks of.
    package func record(_ signal: AccountRestrictionSignal) async {
        do throws(RegistryFailure) {
            switch signal {
            case .restricted(let account, .locked, let reason):
                try await registry.storeLock(AccountLock(reason: reason), for: account)
            case .restricted(let account, .suspended, _), .lifted(let account):
                try await registry.clearLock(of: account)
            }
        } catch {
            Log.identity.error("an account lock could not be kept in the registry: \(String(describing: error), privacy: .public)")
        }
    }
}
