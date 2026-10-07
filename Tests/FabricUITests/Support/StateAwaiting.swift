import Observation

@testable import FabricUI

/// Waits for a form model to reach a state the predicate accepts and returns it.
///
/// The wait is driven by the model's own observation: it reads `state`, and when the predicate refuses, suspends
/// until observation reports the next change, so there is no sleep and no polling; a model that never gets there
/// ends with the test's time limit.
@MainActor
func awaitState<State: Equatable>(of model: StateModel<State>, where predicate: (State) -> Bool) async -> State {
    while true {
        let current = model.state
        if predicate(current) {
            return current
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = model.state
            } onChange: {
                continuation.resume()
            }
        }
    }
}
