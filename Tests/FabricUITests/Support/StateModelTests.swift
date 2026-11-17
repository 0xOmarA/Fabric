import FabricCore
import FabricPresentation
import FabricTestTime
import Observation
import Testing

@testable import FabricUI

/// A model with two states, for the base class tests.
@MainActor
private final class Switch: StateModel<Bool> {}

/// A form with one attempt runner registered with its settle hook, whose operation waits for `release`.
@MainActor
private final class Attempting: StateModel<Int> {
    /// The registered runner.
    private let runner: AttemptRunner<Int>

    /// A form at 0 timing its attempts on `time`.
    init(time: TimeSource) {
        runner = AttemptRunner(time: time)
        super.init(0)
        settles(on: runner)
    }

    /// Starts an attempt that answers `value` once `release` opens and moves the form to it.
    func attempt(answering value: Int, after release: EventLatch) {
        runner.start(limit: .seconds(30)) {
            await release.wait()
            return value
        } ended: { [weak self] end in
            if case .finished(let answered) = end {
                self?.move(to: answered)
            }
        }
    }
}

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

    /// `settled()` returns once the registered runner's operation has answered and its state is applied, and not while
    /// the operation still runs; a model with nothing running is settled at once.
    ///
    /// The settler is a tracked task, so after `settle()` it has either parked in `settled()` or run to its end; the
    /// operation is not tracked, so the test awaits the settler itself once it lets the operation answer.
    @Test func settledWaitsForTheRegisteredRunner() async {
        // Arrange
        let time = ManualTimeSource()
        let model = Attempting(time: time.timeSource)
        let release = EventLatch()
        let settled = EventLatch()
        let idleBefore = model.isSettled
        model.attempt(answering: 5, after: release)
        let settler: @MainActor () async -> Int = {
            await model.settled()
            settled.open()
            return model.state
        }
        let settling = time.timeSource.activity.root("settler", operation: settler)
        await time.settle()

        // Act
        let whileRunning = settled.isOpen
        release.open()
        let stateWhenSettled = await settling.value

        // Assert
        #expect(idleBefore)
        #expect(whileRunning == false)
        #expect(stateWhenSettled == 5)
        #expect(model.isSettled)
    }

    /// `change(from:)` returns at the model's next move, not before, and at once when the model already moved.
    @Test func changeFromSeenReturnsAtTheNextMove() async {
        // Arrange
        let time = ManualTimeSource()
        let model = Switch(false)
        let changed = EventLatch()
        let watcher: @MainActor () async -> Void = {
            await model.change(from: false)
            changed.open()
        }
        time.timeSource.activity.root("watcher", operation: watcher)
        await time.settle()

        // Act
        let beforeMove = changed.isOpen
        model.move(to: true)
        await time.settle()
        await model.change(from: false)

        // Assert
        #expect(beforeMove == false)
        #expect(changed.isOpen)
    }
}
