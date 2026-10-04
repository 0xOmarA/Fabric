internal import Synchronization

/// The one refresh of an account that is running now (EI 1.10, single flight inside the owner).
///
/// The caller that starts a refresh runs it in its own task; every caller that arrives meanwhile parks here and
/// gets the same outcome, so no unstructured task is created (BB 6.4). A yield that cannot wait any longer
/// aborts the flight through `abort`, which cancels the running request structurally (the refresh body races a
/// waiter on the signal inside a task group).
final class RefreshFlight: Sendable {
    /// Notified once to cancel the running refresh.
    let abort = TimerSignal()
    /// The parked callers, or the outcome once the flight ended.
    private let state = Mutex(FlightState.running([]))

    /// A flight that is running.
    init() {}

    /// The flight's outcome: at once when it already ended, otherwise once the running caller finishes it.
    func outcome() async -> RefreshOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<RefreshOutcome, Never>) in
            let ended = state.withLock { state -> RefreshOutcome? in
                switch state {
                case .running(let waiters):
                    state = .running(waiters + [continuation])
                    return nil
                case .ended(let outcome):
                    return outcome
                }
            }
            if let ended {
                continuation.resume(returning: ended)
            }
        }
    }

    /// Ends the flight with `outcome` and resumes every parked caller with it.
    func finish(_ outcome: RefreshOutcome) {
        let waiters = state.withLock { state -> [CheckedContinuation<RefreshOutcome, Never>] in
            switch state {
            case .running(let waiters):
                state = .ended(outcome)
                return waiters
            case .ended:
                return []
            }
        }
        waiters.forEach { $0.resume(returning: outcome) }
    }
}

/// Whether a flight is still running.
private enum FlightState {
    /// Running, with the callers parked on it.
    case running([CheckedContinuation<RefreshOutcome, Never>])
    /// Ended with this outcome.
    case ended(RefreshOutcome)
}
