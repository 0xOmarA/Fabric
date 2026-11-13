package import FabricAccount
package import FabricCore
internal import Synchronization

/// Every account's estimate of its homeserver's clock in this process (backbone 3.7, Law 14; agent access 4.7, 11,
/// 12.1): each account context registers the estimate its sender feeds from the `Date` of every response, so a part
/// that is no account's owner (agent access's quotas, step expiries and activity times) reads the same clock the
/// account's own runtime reads. One book per process: the agent's and the host's roots hand the same book to every
/// episode's environment, so an episode's contexts replace the previous episode's estimates.
///
/// A process that does not own an account sends none of its requests, so its context's estimate sees no `Date`: an
/// agent that only observes an account the app owns, production's default. `now(on:time:asking:)` reads the clock for
/// such a part, asking the homeserver for a `Date` (`ProcessAccess.serverTime(of:)`: one `/versions` request) while no
/// estimate of the account has seen one, and feeds it to the account's estimate, which then runs on the continuous
/// clock as an owner's does between its responses (CR-W12-114).
///
/// ```swift
/// book.register(estimate, for: account)
/// if case .known(let now) = book.now(on: account) { charge(at: now) }
/// if case .known(let now) = await book.now(on: account, time: time, asking: { await versionsDate() }) { stamp(now) }
/// ```
package final class HomeserverClockBook: Sendable {
    /// The token pairs this process received without a schedule on the homeserver's clock, and when they arrived on the
    /// process's continuous clock: the sign-in's pair recorded by the store creation, each later one by the lease's
    /// refresher (EI 1.10).
    package let arrivals = TokenArrivals()
    /// The newest registered estimate of each account.
    private let estimates = Mutex<[AccountKey: ServerClockEstimate]>([:])
    /// The accounts whose homeserver is being asked for a `Date` now, so concurrent readings share one request.
    private let asking = Mutex<Set<AccountKey>>([])
    /// Notified whenever a request of `asking` ended.
    private let asked = WakeSignal()
    /// When each account's last request gave no `Date`, so the readings of the next `askRetry` do not ask again.
    private let failed = Mutex<[AccountKey: FailedAsk]>([:])

    /// How long after a request that gave no `Date` the readings answer unknown without asking again: the retry the
    /// quotas tell a refused client (agent access 12.1), so a server that does not answer gets one request a second.
    package static let askRetry = Duration.seconds(1)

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

    /// The homeserver's time now for `account`, asking the server when no estimate of it has seen a `Date` yet:
    /// `ask` answers the `Date` of a response the homeserver gave outside the account's own sender, which feeds the
    /// account's registered estimate, or one measuring on `time` when no context registered one. One request per
    /// account runs at a time: a caller that finds one running waits for its end (or its own cancellation) and answers
    /// what it gave. Unknown while `ask` gives no `Date`; a reading `askRetry` or more after such a request, on `time`'s
    /// continuous clock, asks again, and the readings before it answer unknown at once.
    package func now(
        on account: AccountKey, time: TimeSource, asking ask: @Sendable () async -> Knowledge<ServerInstant>
    ) async -> Knowledge<ServerInstant> {
        if case .known(let now) = now(on: account) {
            return .known(now)
        }
        if let failure = failed.withLock({ $0[account] }), failure.clock.now < failure.at.advanced(by: Self.askRetry) {
            return .unknown(.notYetLoaded)
        }
        guard asking.withLock({ $0.insert(account).inserted }) else {
            while !Task.isCancelled {
                let generation = asked.generation
                guard asking.withLock({ $0.contains(account) }) else {
                    break
                }
                await asked.wait(since: generation)
            }
            return now(on: account)
        }
        let date = await ask()
        observe(date, for: account, time: time)
        failed.withLock { failed in
            if case .known = date {
                failed[account] = nil
            } else {
                let clock = OpenedClock.continuous(of: time)
                failed[account] = FailedAsk(clock: clock, at: clock.now)
            }
        }
        asking.withLock { _ = $0.remove(account) }
        asked.notify()
        return now(on: account)
    }

    /// Feeds `serverDate` to `account`'s registered estimate, registering one measuring on `time` when none was.
    private func observe(_ serverDate: Knowledge<ServerInstant>, for account: AccountKey, time: TimeSource) {
        let estimate = estimates.withLock { estimates in
            if let registered = estimates[account] {
                return registered
            }
            let made = ServerClockEstimate(time: time)
            estimates[account] = made
            return made
        }
        estimate.observe(serverDate)
    }
}

/// A request for a homeserver's `Date` that gave none, and when on the continuous clock it ended.
private struct FailedAsk: Sendable {
    /// The clock `at` was read on.
    let clock: OpenedClock
    /// When the request ended.
    let at: ClockReading
}
