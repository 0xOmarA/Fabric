@testable import FabricAppRole
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The bounded waits before `finishLaunching` (backbone 1.4.1, PN 1.8.7): the main thread blocks on a launch step for
/// as long as its `LaunchBound` lets it, and a step the bound gave up on ends with the fallback, never with a guess. The
/// bounds here are decided by the test, so neither outcome waits on real time. The waits run on the main actor, as the
/// role's entry point runs them, while the step runs on a detached task.
@MainActor
@Suite
struct BlockingWaitTests {
    /// A step that signals before its bound gives up yields its own value.
    @Test func launchStepThatFinishesWithinItsBoundGivesItsValue() {
        // Arrange
        let bound = UntilSignalledBound()

        // Act
        let value = BlockingWait.value(within: .seconds(5), on: bound, orElse: -1) { 7 }

        // Assert
        #expect(value == 7)
        #expect(bound.limits == [.seconds(5)])
    }

    /// A step still running when its bound gives up ends with the fallback, even though it finishes afterwards.
    @Test func launchStepThatOutlastsItsBoundGivesTheFallback() async {
        // Arrange
        let release = EventLatch()
        let finished = EventLatch()

        // Act
        let value = BlockingWait.value(within: .seconds(5), on: GivenUpBound(), orElse: -1) {
            _ = await release.wait()
            finished.open()
            return 7
        }
        release.open()
        _ = await finished.wait()

        // Assert
        #expect(value == -1)
    }
}

/// A bound that waits for the step's signal however long it takes, recording the limits it was asked for.
private final class UntilSignalledBound: LaunchBound {
    /// The limits asked for, in order.
    private let asked = Mutex<[Duration]>([])

    /// A bound that asked nothing yet.
    init() {}

    /// The limits asked for.
    var limits: [Duration] {
        asked.withLock { $0 }
    }

    /// Waits on `done` with no limit.
    func wait(on done: DispatchSemaphore, within limit: Duration) -> LaunchStepEnd {
        asked.withLock { $0.append(limit) }
        done.wait()
        return .finished
    }
}

/// A bound that has already run out when the wait starts.
private struct GivenUpBound: LaunchBound {
    /// Gives up at once.
    func wait(on done: DispatchSemaphore, within limit: Duration) -> LaunchStepEnd {
        .outOfTime
    }
}
