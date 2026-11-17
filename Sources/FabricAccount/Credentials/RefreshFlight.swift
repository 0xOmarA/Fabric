internal import FabricCore
internal import Synchronization

/// The one refresh of an account that is running now (EI 1.10, single flight inside the owner).
///
/// The caller that starts a refresh runs it in its own task; every caller that arrives meanwhile parks here and
/// gets the same outcome, so no unstructured task is created (BB 6.4). A yield that cannot wait any longer
/// aborts the flight through `abort`, which cancels the running request structurally (the refresh body races a
/// waiter on the signal inside a tracked task group). Every wait here is a tracked wait (backbone 3.7), so a manual
/// clock sees a joined caller as parked.
final class RefreshFlight: Sendable {
    /// The generation of `abort` and `ended` while the flight runs: each is notified at most once, so a wait since it
    /// ends once the flight was aborted or ended.
    static let running = 0

    /// Notified once to cancel the running refresh.
    let abort = WakeSignal()
    /// Notified once when the flight ends, so a yield races the end against its deadline (`OpenedClock.wait`).
    let ended = WakeSignal()
    /// The parked callers, or the outcome once the flight ended.
    private let state = Mutex(FlightState.running([]))
    /// Notified each time a caller parks on the flight (`TokenRefresher.joinChanges`).
    private let joined: WakeSignal

    /// A flight that is running, notifying `joined` as callers park on it.
    init(joined: WakeSignal) {
        self.joined = joined
    }

    /// The flight's outcome: at once when it already ended, otherwise once the running caller finishes it. The wait
    /// ignores the caller's cancellation: the refresh it joined still ends, and its outcome is what the caller reports.
    func outcome() async -> RefreshOutcome {
        await TrackedContinuation.wait { (resumer: TrackedResumer<RefreshOutcome, Never>) in
            let ended = state.withLock { state -> RefreshOutcome? in
                switch state {
                case .running(let waiters):
                    state = .running(waiters + [resumer])
                    joined.notify()
                    return nil
                case .ended(let outcome):
                    return outcome
                }
            }
            if let ended {
                resumer.resume(returning: ended)
            }
        }
    }

    /// The callers parked on the flight now; none once it ended.
    var parked: Int {
        state.withLock { state in
            switch state {
            case .running(let waiters): waiters.count
            case .ended: 0
            }
        }
    }

    /// Ends the flight with `outcome` and resumes every parked caller with it.
    func finish(_ outcome: RefreshOutcome) {
        let waiters = state.withLock { state -> [TrackedResumer<RefreshOutcome, Never>] in
            switch state {
            case .running(let waiters):
                state = .ended(outcome)
                return waiters
            case .ended:
                return []
            }
        }
        waiters.forEach { $0.resume(returning: outcome) }
        ended.notify()
    }
}

/// Whether a flight is still running.
private enum FlightState {
    /// Running, with the callers parked on it.
    case running([TrackedResumer<RefreshOutcome, Never>])
    /// Ended with this outcome.
    case ended(RefreshOutcome)
}
