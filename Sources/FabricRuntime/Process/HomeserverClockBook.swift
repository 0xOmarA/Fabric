package import FabricAccount
package import FabricCore
internal import Synchronization
internal import os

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
/// Nothing waits for ever on that clock, and nothing asks for ever:
///
/// | The ask | Then |
/// |---------|------|
/// | answered with a readable `Date` | the server's time, fed to the account's estimate |
/// | answered without one (a proxy dropped, doubled or garbled it; an error answer) | the Mac's clock stands in for the account at once, logged once; no further ask |
/// | not answered (no path, a timeout, no running episode) | unknown; the next ask waits 1 s, then 2, 4… up to `askBackoffCap`; after `standInAfter` of unanswered asks the Mac's clock stands in, and the asks go on at that cap, so a server that answers again replaces it |
///
/// The stand-in never goes back, and a `Date` the account's estimate sees (its owner's responses, or a later ask)
/// replaces it.
///
/// ```swift
/// book.register(estimate, for: account)
/// if case .known(let now) = book.now(on: account) { charge(at: now) }
/// if case .known(let now) = await book.now(on: account, time: time, asking: { await versionsAnswer() }) { stamp(now) }
/// ```
package final class HomeserverClockBook: Sendable {
    /// The newest registered estimate of each account.
    private let estimates = Mutex<[AccountKey: ServerClockEstimate]>([:])
    /// The accounts whose homeserver is being asked for a `Date` now, so concurrent readings share one request.
    private let asking = Mutex<Set<AccountKey>>([])
    /// Notified whenever a request of `asking` ended.
    private let asked = WakeSignal()
    /// Each account's unanswered asks since its last answer.
    private let failed = Mutex<[AccountKey: FailedAsks]>([:])
    /// The accounts whose time the Mac's clock stands in for.
    private let standIns = Mutex<[AccountKey: MacStandIn]>([:])

    /// How long after the first unanswered ask the next one waits; each further unanswered ask doubles it.
    package static let askRetry = Duration.seconds(1)
    /// The longest wait between two asks of a server that does not answer.
    package static let askBackoffCap = Duration.seconds(60)
    /// How long asks go unanswered before the Mac's clock stands in: the bound of a send's wait for the server
    /// (three minutes), so agent access and the send path give up on the server's clock alike.
    package static let standInAfter = Duration.seconds(180)

    /// An empty book.
    package init() {}

    /// Makes `estimate` the clock of `account`, replacing an earlier context's.
    package func register(_ estimate: ServerClockEstimate, for account: AccountKey) {
        estimates.withLock { $0[account] = estimate }
    }

    /// The homeserver's time now for `account`, or the Mac's standing in for it; unknown before any context of the
    /// account saw a `Date` and before the stand-in began.
    package func now(on account: AccountKey) -> Knowledge<ServerInstant> {
        if case .known(let now) = estimates.withLock({ $0[account] })?.now ?? .unknown(.notYetLoaded) {
            return .known(now)
        }
        guard let standIn = standIns.withLock({ $0[account] }) else {
            return .unknown(.notYetLoaded)
        }
        return .known(standIn.now())
    }

    /// The homeserver's time now for `account`, asking the server when no estimate of it has seen a `Date` yet and the
    /// Mac's clock does not stand in for it: `ask` answers what one request to the homeserver outside the account's own
    /// sender got, a `Date` feeding the account's registered estimate (or one measuring on `time` when no context
    /// registered one). One request per account runs at a time: a caller that finds one running waits for its end (or
    /// its own cancellation) and answers what it gave. Between unanswered asks the readings answer at once, unknown or
    /// the stand-in, without asking (the backoff of the type's table).
    package func now(on account: AccountKey, time: TimeSource, asking ask: @Sendable () async -> ServerTimeAnswer) async -> Knowledge<ServerInstant> {
        if case .known(let now) = estimates.withLock({ $0[account] })?.now ?? .unknown(.notYetLoaded) {
            return .known(now)
        }
        if standIns.withLock({ $0[account]?.reason }) == .undated {
            return now(on: account)
        }
        if let failure = failed.withLock({ $0[account] }), failure.clock.now < failure.last.advanced(by: failure.backoff) {
            return now(on: account)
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
        let answer = await ask()
        record(answer, for: account, time: time)
        asking.withLock { _ = $0.remove(account) }
        asked.notify()
        return now(on: account)
    }

    /// Records what one ask got: a `Date` feeds the estimate and ends a stand-in; an answer without one makes the Mac's
    /// clock stand in; no answer counts toward the backoff and, after `standInAfter`, the stand-in.
    private func record(_ answer: ServerTimeAnswer, for account: AccountKey, time: TimeSource) {
        switch answer {
        case .dated(let date):
            estimate(of: account, time: time).observe(.known(date))
            failed.withLock { $0[account] = nil }
            let ended = standIns.withLock { $0.removeValue(forKey: account) != nil }
            if ended {
                Log.agentAccess.notice("an account's homeserver answered with a readable Date; its clock replaces this Mac's")
            }
        case .undated:
            failed.withLock { $0[account] = nil }
            standIn(for: account, time: time, reason: .undated)
        case .noAnswer:
            let failure = failed.withLock { failed -> FailedAsks in
                let next: FailedAsks
                if let earlier = failed[account] {
                    next = earlier.followed(at: earlier.clock.now)
                } else {
                    let clock = OpenedClock.continuous(of: time)
                    let now = clock.now
                    next = FailedAsks(clock: clock, first: now, last: now, count: 1)
                }
                failed[account] = next
                return next
            }
            if failure.first.duration(to: failure.last) >= Self.standInAfter {
                standIn(for: account, time: time, reason: .unanswered)
            }
        }
    }

    /// Makes the Mac's clock stand in for `account`, logged once per stand-in.
    private func standIn(for account: AccountKey, time: TimeSource, reason: StandInReason) {
        let began = standIns.withLock { standIns -> Bool in
            guard standIns[account] == nil else {
                return false
            }
            standIns[account] = MacStandIn(clock: time.mac, reason: reason)
            return true
        }
        guard began else {
            return
        }
        switch reason {
        case .undated:
            Log.agentAccess.notice("an account's homeserver answered without a readable Date header; this Mac's clock stands in for its time")
        case .unanswered:
            Log.agentAccess.notice("an account's homeserver gave no answer for three minutes; this Mac's clock stands in for its time")
        }
    }

    /// `account`'s registered estimate, registering one measuring on `time` when none was.
    private func estimate(of account: AccountKey, time: TimeSource) -> ServerClockEstimate {
        estimates.withLock { estimates in
            if let registered = estimates[account] {
                return registered
            }
            let made = ServerClockEstimate(time: time)
            estimates[account] = made
            return made
        }
    }
}

/// What one request to a homeserver for its time got.
package enum ServerTimeAnswer: Sendable, Equatable {
    /// An answer with a readable `Date`.
    case dated(ServerInstant)
    /// An answer, an error answer included, without a readable `Date`: the server will not tell its time.
    case undated
    /// No answer: no path, a timeout, no running episode, the account not registered.
    case noAnswer
}

/// The unanswered asks of one account since its last answer.
private struct FailedAsks: Sendable {
    /// The clock the readings were taken on.
    let clock: OpenedClock
    /// When the first unanswered ask ended.
    let first: ClockReading
    /// When the last one ended.
    let last: ClockReading
    /// How many there were.
    let count: Int

    /// How long after the last one the next ask waits: `askRetry` doubled for each earlier one, at most `askBackoffCap`.
    var backoff: Duration {
        min(HomeserverClockBook.askRetry * (1 << min(count - 1, 16)), HomeserverClockBook.askBackoffCap)
    }

    /// These asks and one more that ended at `at`.
    func followed(at reading: ClockReading) -> FailedAsks {
        FailedAsks(clock: clock, first: first, last: reading, count: count + 1)
    }
}

/// Why the Mac's clock stands in for an account.
private enum StandInReason: Sendable, Equatable {
    /// The server answered without a readable `Date`.
    case undated
    /// The server gave no answer for `standInAfter`.
    case unanswered
}

/// The Mac's clock standing in for one account's homeserver clock; it never goes back.
private final class MacStandIn: Sendable {
    /// The Mac's clock.
    private let clock: MacClock
    /// Why it stands in.
    let reason: StandInReason
    /// The latest time answered.
    private let latest = Mutex<ServerInstant?>(nil)

    /// A stand-in reading `clock`.
    init(clock: MacClock, reason: StandInReason) {
        self.clock = clock
        self.reason = reason
    }

    /// The Mac's time now, never earlier than an earlier answer.
    func now() -> ServerInstant {
        let reading = clock.now()
        return latest.withLock { latest in
            let answer = max(reading, latest ?? reading)
            latest = answer
            return answer
        }
    }
}
