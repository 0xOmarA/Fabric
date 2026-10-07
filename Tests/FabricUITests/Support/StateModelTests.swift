import Observation
import Testing

@testable import FabricUI

/// A model with two states, for the base class tests.
@MainActor
private final class Switch: StateModel<Bool> {}

/// Counts how often observation reported a change.
@MainActor
private final class ChangeCounter {
    /// The reports so far.
    private(set) var count = 0

    /// Reads `model.state` and registers for its next change; every report registers again.
    func watch(_ model: Switch) {
        withObservationTracking {
            _ = model.state
        } onChange: { [self] in
            MainActor.assumeIsolated {
                count += 1
                watch(model)
            }
        }
    }
}

/// `StateModel`: one observed state that moves only to different values.
@MainActor
struct StateModelTests {
    /// Moving to a different state is visible to observers and changes the value read back.
    @Test func movingToADifferentStateNotifiesObserversOnce() {
        // Arrange
        let model = Switch(false)
        let counter = ChangeCounter()
        counter.watch(model)

        // Act
        model.move(to: true)

        // Assert
        #expect(model.state == true)
        #expect(counter.count == 1)
    }

    /// Moving to the state the model already has reports nothing.
    @Test func movingToTheSameStateNotifiesNobody() {
        // Arrange
        let model = Switch(true)
        let counter = ChangeCounter()
        counter.watch(model)

        // Act
        model.move(to: true)

        // Assert
        #expect(model.state == true)
        #expect(counter.count == 0)
    }
}
