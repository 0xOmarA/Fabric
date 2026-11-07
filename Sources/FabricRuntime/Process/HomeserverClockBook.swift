package import FabricAccount
package import FabricCore
internal import Synchronization

/// Every account's estimate of its homeserver's clock in this process (backbone 3.7, Law 14; agent access 4.7, 11,
/// 12.1): each account context registers the estimate its sender feeds from the `Date` of every response, so a part
/// that is no account's owner (agent access's quotas, step expiries and activity times) reads the same clock the
/// account's own runtime reads. One book per process: the agent's and the host's roots hand the same book to every
/// episode's environment, so an episode's contexts replace the previous episode's estimates.
///
/// ```swift
/// book.register(estimate, for: account)
/// if case .known(let now) = book.now(on: account) { charge(at: now) }
/// ```
package final class HomeserverClockBook: Sendable {
    /// The newest registered estimate of each account.
    private let estimates = Mutex<[AccountKey: ServerClockEstimate]>([:])

    /// An empty book.
    package init() {}

    /// Makes `estimate` the clock of `account`, replacing an earlier context's.
    package func register(_ estimate: ServerClockEstimate, for account: AccountKey) {
        estimates.withLock { $0[account] = estimate }
    }

    /// The homeserver's time now for `account`; unknown before any context of the account saw a `Date`.
    package func now(on account: AccountKey) -> Knowledge<ServerInstant> {
        guard let estimate = estimates.withLock({ $0[account] }) else {
            return .unknown(.notYetLoaded)
        }
        return estimate.now
    }
}
