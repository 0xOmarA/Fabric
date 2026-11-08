import FabricCore
import FabricPresentation
import FabricTestTime
import Synchronization
import Testing

/// `ModelTasks`' census counter (backbone 6.4, CR-W13-70): every task of a root counts in `tasks.modelTasks` from its
/// spawn until its operation returns, also after its model went away, so the census is back at the baseline once the
/// work ended. The tasks are tracked tasks of a manual time source, read after `settle()`.
@MainActor
struct ModelTasksCensusTests {
    /// The counter.
    private static let live = CensusMeasure.live(CensusName("tasks.modelTasks"))

    /// Two tasks waiting on a latch count two; once the latch opens and they return, the census is where it started.
    @Test func spawnedTasksCountUntilTheirOperationsReturn() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let tasks = ModelTasks(census: census)
        let release = EventLatch()
        let before = census.snapshot()
        for label in ["first", "second"] {
            tasks.spawn(tracked: time.activity, label) { await release.wait() }
        }
        await time.settle()
        let waiting = census.snapshot()[Self.live]

        // Act
        release.open()
        await time.settle()

        // Assert
        #expect(waiting == 2)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// A root that goes away cancels its tasks; a task that keeps waiting stays counted until its operation returns, so
    /// a window closed while its listener still waits shows the listener, and the count falls once it ended.
    @Test func aTaskOfARootThatWentAwayCountsUntilItReturns() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let release = UncancellableGate()
        let before = census.snapshot()
        var tasks: ModelTasks? = ModelTasks(census: census)
        tasks?.spawn(tracked: time.activity, "listener") { await release.pass() }
        await time.settle()

        // Act
        tasks = nil
        await time.settle()
        let afterRootWent = census.snapshot()[Self.live]
        release.open()
        await time.settle()

        // Assert
        #expect(afterRootWent == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }
}

/// A gate whose passer waits until `open()` whatever happens to its task, as a listener that does not react to its
/// cancellation would: a tracked wait with no cancellation handler.
private final class UncancellableGate: Sendable {
    /// The parked passer, or whether the gate is open.
    private let state = Mutex(GateState.closed(waiting: nil))

    /// A closed gate.
    init() {}

    /// Waits until the gate opens; cancellation does not end the wait.
    func pass() async {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let open = state.withLock { state -> Bool in
                guard case .closed = state else {
                    return true
                }
                state = .closed(waiting: resumer)
                return false
            }
            if open {
                resumer.resume(returning: ())
            }
        }
    }

    /// Opens the gate and lets the waiting passer through.
    func open() {
        let waiting = state.withLock { state -> TrackedResumer<Void, Never>? in
            guard case .closed(let waiting) = state else {
                return nil
            }
            state = .open
            return waiting
        }
        waiting?.resume(returning: ())
    }
}

/// Where an `UncancellableGate` stands.
private enum GateState {
    /// Closed, with the passer parked at it if one arrived.
    case closed(waiting: TrackedResumer<Void, Never>?)
    /// Open.
    case open
}
