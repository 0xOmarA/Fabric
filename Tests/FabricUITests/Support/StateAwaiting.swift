import Observation
import Synchronization

@testable import FabricUI

/// Waits for a form model to reach a state the predicate accepts and returns it.
///
/// The wait is driven by the model's own observation: it reads `state`, and when the predicate refuses, suspends
/// until observation reports the next change, so there is no sleep and no polling. The wait ends when the test's
/// task is cancelled (its time limit passed) and then returns the state the model is in, so a model that never gets
/// there fails the test's assertions instead of hanging the suite.
@MainActor
func awaitState<State: Equatable>(of model: StateModel<State>, where predicate: (State) -> Bool) async -> State {
    while true {
        let current = model.state
        if predicate(current) || Task.isCancelled {
            return current
        }
        let wake = ChangeWake()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = model.state
                } onChange: {
                    wake.fire()
                }
                wake.park(continuation)
            }
        } onCancel: {
            wake.fire()
        }
    }
}

/// Suspends the calling task until `condition` holds, giving other tasks the thread in between, and returns early
/// when the task is cancelled (the test's time limit passed), so a condition that never comes true fails the
/// test's assertions instead of hanging the suite.
func yieldUntil(_ condition: () -> Bool, isolation: isolated (any Actor)? = #isolation) async {
    while !condition() && !Task.isCancelled {
        await Task.yield()
    }
}

/// One wake-up of `awaitState`, raised by an observed change or by cancellation, whichever comes first and in
/// either order relative to the wait being parked; it resumes the wait exactly once.
private final class ChangeWake: Sendable {
    /// Where the wake-up stands.
    private enum Stage {
        /// Nothing happened yet.
        case idle
        /// The wait is parked and not yet woken.
        case parked(CheckedContinuation<Void, Never>)
        /// Woken: a parked wait resumes at once.
        case fired
    }

    /// The stage.
    private let stage = Mutex(Stage.idle)

    /// Raises the wake-up, resuming the parked wait when there is one.
    func fire() {
        let waiting = stage.withLock { stage -> CheckedContinuation<Void, Never>? in
            defer { stage = .fired }
            if case .parked(let continuation) = stage {
                return continuation
            }
            return nil
        }
        waiting?.resume()
    }

    /// Parks `continuation`, or resumes it at once when the wake-up was raised first.
    func park(_ continuation: CheckedContinuation<Void, Never>) {
        let fired = stage.withLock { stage -> Bool in
            if case .fired = stage {
                return true
            }
            stage = .parked(continuation)
            return false
        }
        if fired {
            continuation.resume()
        }
    }
}
