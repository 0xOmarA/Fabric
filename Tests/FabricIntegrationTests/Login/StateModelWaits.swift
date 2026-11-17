import FabricPresentation
import FabricUI

/// The state `model` reaches once `predicate` holds for it, waited for on the model's own state changes
/// (`StateModel.change(from:)`), never on a clock or a poll (docs/TESTING.md 2, "Waiting"). Each sheet step's answer
/// moves the model, so a predicate that holds for every state the step can end in returns whatever the server said; the
/// runner's watchdog is the only hang guard.
@MainActor
func untilState<State: Equatable>(of model: StateModel<State>, _ predicate: (State) -> Bool) async -> State {
    while true {
        let current = model.state
        if predicate(current) {
            return current
        }
        await model.change(from: current)
    }
}
