internal import FabricAccount
internal import FabricCore
internal import FabricStore

/// What keeps an account from being owned once an attempt stopped short of it, which decides what ends the wait that
/// follows (backbone 3.3, 4.6, 5.2; PN 1.3.2; CR-W13-163).
///
/// A condition passes only when something changes (the registry, the scope, the sealing key, the crash loop), and the
/// change wakes the loop. A failed read or store open may pass by itself: a `busy` past `busy_timeout`, an I/O error
/// or a full disk is gone a moment later with no signal to say so, so it is tried again after a backoff.
enum WaitCause: Sendable, Equatable {
    /// Only a change ends the wait.
    case condition
    /// A read or store open failed with this class; `RetryPolicy` decides whether a backoff tries again (the
    /// transient classes) or only a change does (`localFault`).
    case failure(FailureClass)
}

extension WaitCause {
    /// The cause of an account-store failure (backbone 5.2). Only `busy`, `io` and a full disk pass with time alone,
    /// so only they carry their class to the backoff (`storageTransient`, `storageFull`). Every other failure waits
    /// for a change: an unavailable sealing key for the unlock, wake or answer that brings it back (5.2's row, EI 1.6),
    /// a corrupt projection for an owner that rebuilds it (no owner exists before the start, so a backoff would only
    /// fail again), a corrupt store or a newer schema for a repair or an update, a fence or a local fault for a change
    /// of what the attempt read.
    init(store failure: StoreFailure) {
        switch failure {
        case .busy, .io, .diskFull:
            self = .failure(failure.failureClass(under: .salvageReadOnly))
        case .sealingKeyUnavailable, .corruptProjection, .corrupt, .schemaTooNew, .fenced, .positionMoved, .corruptRow, .constraint,
            .projectionOrder:
            self = .condition
        }
    }

    /// The cause of a failed registry read: a store failure's cause as for an account store (the registry is salvaged
    /// read-only too, backbone 2.4); any other registry failure belongs to the write path, so a read that returns one
    /// is a local fault.
    init(registry failure: RegistryFailure) {
        guard case .store(let store) = failure else {
            self = .failure(.localFault)
            return
        }
        self.init(store: store)
    }
}

/// The two clocks of one account's ownership loop, opened once when the loop starts so the readings of all its waits
/// compare (backbone 3.7): the backoff runs on the continuous clock, as every backoff does, and the agent's
/// `ownershipUnavailable` timer on the suspending clock, which counts awake time only (PN 1.10.2).
struct LoopClocks: Sendable {
    /// The continuous clock: the backoff's deadlines.
    let backoff: OpenedClock
    /// The suspending clock: the unavailable timer's deadline.
    let awake: OpenedClock

    /// Both clocks of `time`, opened now.
    init(time: TimeSource) {
        backoff = .continuous(of: time)
        awake = .suspending(of: time)
    }

    /// Whether the unavailable deadline `unavailable` is due no later than the backoff deadline `retry` (none: never
    /// due), measured from now on each one's own clock; both clocks move alike while the machine is awake.
    func unavailableComesFirst(_ unavailable: ClockReading, before retry: ClockReading?) -> Bool {
        guard let retry else {
            return true
        }
        return awake.now.duration(to: unavailable) <= backoff.now.duration(to: retry)
    }
}

/// What ends an account's wait besides a change of what it waits on.
struct WaitDeadlines: Sendable, Equatable {
    /// When the backoff tries again, on the loop's continuous clock; none when only a change does.
    let retry: ClockReading?
    /// When the agent reports `ownershipUnavailable`, on the loop's suspending clock; none in the app, for a reason
    /// without the timer, or once the timer of this run of waits went off.
    let unavailable: ClockReading?

    /// A wait only a change ends.
    static let changeOnly = WaitDeadlines(retry: nil, unavailable: nil)
}

/// When one account's ownership loop tries again besides a change (backbone 4.6; PN 1.3.2, 1.10.2; CR-W13-163): the
/// backoff of a transient failure, and in the agent the `ownershipUnavailable` report.
///
/// The backoff is 4.6's: `RetryPolicy.decide` with the `mustSucceed` profile (2 s, 4 s, 8 s up to 300 s, scaled by
/// the jitter, never giving up) and the number of attempts that failed in a row, reset when an attempt stops for a
/// condition or a lease ran. Like the account set's retry (`AccountSetRetry`, CR-W9-17) it departs from 5.2's `io`
/// rule: the failure is shown and retried without giving up, never left as a pause that nothing ends. The unavailable
/// deadline is two minutes of awake time after the first of a run of waits that each carry the timer, so the retries
/// of a store that stays busy never push it back; a wait without the timer (the stage or the scope rules the account
/// out), a running UI role or an owned lease ends the run.
///
/// ```swift
/// let deadlines = slot.retry.deadlines(after: wait.cause, timer: unavailableTimer(for: wait.reason), clocks: clocks, jitter: jitter)
/// ```
struct OwnershipRetry: Sendable {
    /// The attempts that failed since the last one that did not.
    private var failures = FailedAttempts.none
    /// The agent's `ownershipUnavailable` timer of the current run of waits.
    private var unavailable = UnavailableTimer.off

    /// No failed attempt and no timer yet.
    init() {}

    /// The deadlines of the wait after an attempt that stopped for `cause`, read on `clocks` now; `timer` is the
    /// unavailable timer of the wait's reason (none in the app), and `jitter` scales a backoff delay.
    mutating func deadlines(after cause: WaitCause, timer: Duration?, clocks: LoopClocks, jitter: Jitter) -> WaitDeadlines {
        WaitDeadlines(
            retry: retry(after: cause, jitter: jitter).map { clocks.backoff.now.advanced(by: $0) },
            unavailable: unavailableDeadline(timer: timer, at: clocks.awake.now))
    }

    /// A lease ran, or a UI role runs (the agent stands by): the failure count and the unavailable timer start over.
    mutating func restart() {
        failures = .none
        unavailable = .off
    }

    /// The unavailable deadline of this run of waits passed; the run's later waits do not report again.
    mutating func unavailableDeadlinePassed() {
        unavailable = .passed
    }

    /// The backoff delay after `cause`, counting the failed attempt; none when only a change tries again.
    private mutating func retry(after cause: WaitCause, jitter: Jitter) -> Duration? {
        guard case .failure(let failureClass) = cause else {
            failures = .none
            return nil
        }
        let attempt: RetryAttempt =
            switch failures {
            case .none: .first
            case .failed(let last): last.next
            }
        failures = .failed(attempt)
        switch RetryPolicy.decide(failureClass, profile: .mustSucceed, attempt: attempt, idempotency: .idempotent, jitter: jitter) {
        case .retry(let delay), .verifyThenRetry(let delay):
            return delay
        case .waitForConnectivity, .waitForCredentials, .park, .interpretRejection, .abandonOwnership, .failAsLocalFault, .giveUp:
            return nil
        }
    }

    /// The unavailable deadline of a wait whose reason carries `timer`, arming the timer at `now` when no wait of the
    /// current run armed it.
    private mutating func unavailableDeadline(timer: Duration?, at now: ClockReading) -> ClockReading? {
        guard let timer else {
            unavailable = .off
            return nil
        }
        switch unavailable {
        case .off:
            let deadline = now.advanced(by: timer)
            unavailable = .armed(deadline)
            return deadline
        case .armed(let deadline):
            return deadline
        case .passed:
            return nil
        }
    }
}

/// The failed attempts in a row.
private enum FailedAttempts: Sendable {
    /// The last attempt did not fail, or none ran yet.
    case none
    /// The attempts up to this one failed.
    case failed(RetryAttempt)
}

/// The agent's `ownershipUnavailable` timer of one run of waits (PN 1.10.2).
private enum UnavailableTimer: Sendable {
    /// No wait of the current run carries the timer.
    case off
    /// It goes off at this reading of the loop's suspending clock.
    case armed(ClockReading)
    /// It went off; the run's later waits do not report again.
    case passed
}
