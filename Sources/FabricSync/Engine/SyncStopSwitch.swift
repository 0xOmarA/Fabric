package import FabricCore
internal import Synchronization

/// The stop an owner's runtime sets for its sync engine (DC 6.3 step 5; backbone 3.3; attacks R3-PERFORMANCE-01,
/// R3-PERFORMANCE-04, R3-PERFORMANCE-10).
///
/// A yield (`requested`, or the agent's standby check finding the app) never stops a response that is being
/// received or applied, since its server compute is paid: the engine finishes it through the final unit and then
/// returns. A yield that arrives while the request has received no byte cancels the request at once, whatever its
/// timeout profile: nothing yet proves the server is working, and a cancelled request acknowledges nothing.
/// `terminating`, `loggingOut` and `fenced` cancel the request in flight whatever it received and stop at the next
/// unit boundary (the next owner re-requests from the same `since` and re-applies idempotently, backbone 2.2).
///
/// A reference type shared by the runtime and the engine; its state is a mutex-guarded value.
///
/// ```swift
/// let stop = SyncStopSwitch()
/// let engine = SyncEngine(parts: parts, stop: stop)
/// stop.request(.requested)       // the app launched: yield
/// ```
package final class SyncStopSwitch: Sendable {
    /// The requested stop.
    private let state = Mutex(SyncStopState.running)
    /// Notified by every request, so the engine's waits for a stop are tracked waits (backbone 3.7, CR-W13-37).
    private let requested = WakeSignal()
    /// How many retries the runtime asked for (`retrySoon()`).
    private let retries = Mutex(0)
    /// Notified by every stop request and every retry request: what a wait that a retry request ends waits on.
    private let stopOrRetry = WakeSignal()

    /// A switch with no stop requested.
    package init() {}

    /// Requests a stop; a stronger reason replaces a weaker one (`fenced` over `loggingOut` over `terminating` over
    /// `requested`), never the other way.
    package func request(_ reason: SyncStopReason) {
        state.withLock { stop in
            switch stop {
            case .stopping(let current) where current.strength >= reason.strength:
                break
            case .stopping, .running:
                stop = .stopping(reason)
            }
        }
        requested.notify()
        stopOrRetry.notify()
    }

    /// Asks the engine and the bootstrap job to try again now: the network path returned or changed, the Mac woke, or
    /// the person acted (brought Fabric forward). Each admits at most one such request per
    /// `RetryPolicy.attemptResetInterval` (`RecoveryResets`): an admitted one ends its pause after connection failures
    /// (the bootstrap's after any failed chunk) and starts its count again; other waits are unchanged.
    package func retrySoon() {
        retries.withLock { $0 += 1 }
        stopOrRetry.notify()
    }

    /// How many retries the runtime asked for so far.
    var retryRequests: Int {
        retries.withLock { $0 }
    }

    /// Whether a stop is requested, and why.
    package var current: SyncStopState {
        state.withLock { $0 }
    }

    /// Returns when a stop is requested (at once when one already is) or the calling task is cancelled. The
    /// generation is read before the state, so a request between the two moves it and the wait returns at once.
    func waitForStop() async {
        let generation = requested.generation
        if case .stopping = current {
            return
        }
        await requested.wait(since: generation)
    }

    /// Waits `delay` on `clock` or until a stop is requested, whichever comes first, as one tracked race
    /// (`OpenedClock.wait(for:or:since:)`); `.cancelled` when the calling task was cancelled. The engine's backoffs
    /// wait here, and so does its supervisor's restart backoff (FabricRuntime's `SupervisionStop`).
    package func sleep(for delay: Duration, on clock: OpenedClock) async -> TimedWake {
        let generation = requested.generation
        if case .stopping = current {
            return .signalled
        }
        return await clock.wait(for: delay, or: requested, since: generation)
    }

    /// Waits until `deadline` on `clock`, or until a stop or a retry later than the `seen`th is requested, whichever
    /// comes first, as one tracked race; `.cancelled` when the calling task was cancelled.
    func sleep(until deadline: ClockReading, on clock: OpenedClock, retriesAfter seen: Int) async -> TimedWake {
        let generation = stopOrRetry.generation
        if case .stopping = current {
            return .signalled
        }
        if retryRequests != seen {
            return .signalled
        }
        return await clock.wait(until: deadline, or: stopOrRetry, since: generation)
    }
}

/// Why an owner stops its sync engine (backbone 3.3 `YieldReason`).
package enum SyncStopReason: Sendable, Equatable {
    /// A higher-priority process asked: finish a flowing response, cancel a byte-less request.
    case requested
    /// The process is quitting: stop at the next unit boundary.
    case terminating
    /// The account is logging out: cancel the sync work at once.
    case loggingOut
    /// The writer was fenced: stop at once.
    case fenced

    /// The precedence of reasons.
    fileprivate var strength: Int {
        switch self {
        case .requested: 0
        case .terminating: 1
        case .loggingOut: 2
        case .fenced: 3
        }
    }

    /// Whether the reason lets a response that has received bytes finish.
    package var finishesFlowingResponse: Bool {
        switch self {
        case .requested: true
        case .terminating, .loggingOut, .fenced: false
        }
    }
}

/// Whether a stop is requested.
package enum SyncStopState: Sendable, Equatable {
    /// No stop.
    case running
    /// A stop for this reason.
    case stopping(SyncStopReason)
}
