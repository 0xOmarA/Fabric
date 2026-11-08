import FabricCore
import FabricRuntime
import Synchronization
import Testing

/// Work that ignores cancellation, run abandonable (backbone 3.3, 3.7; PN 1.13): a cancelled waiter returns at once while
/// the work still blocks, and the value the work returns afterwards goes to the disposal, never to the waiter. The
/// waiter and the work are tracked tasks of the caller's activity, so a manual clock sees quiescence while the work
/// blocks outside, and every step here waits for the activity rather than for a signal of the test.
struct AbandonableWorkTests {
    /// The work blocks on a gate that ignores cancellation; its waiter is cancelled and returns `abandoned` while the
    /// work still blocks; once the gate opens, the work's value is disposed of.
    @Test
    func cancelledWaiterReturnsWhileWorkBlocksAndLateValueIsDisposed() async {
        // Arrange
        let activity = Activity.tracked()
        let gate = BlockingGate()
        let disposed = DisposedValues()
        let waiter = activity.root("test.waiter") {
            await AbandonableWork.run("test.work", { () async -> Int in
                await gate.pass()
                return 7
            }, disposingLate: { disposed.record($0) })
        }
        await activity.quiescent()

        // Act
        waiter.cancel()
        let outcome = await waiter.value
        let disposedWhileBlocked = disposed.values
        gate.open()
        await activity.quiescent()

        // Assert
        #expect(Self.describe(outcome) == "abandoned")
        #expect(disposedWhileBlocked.isEmpty)
        #expect(disposed.values == [7])
    }

    /// The work returns while its waiter waits: the waiter gets the value and nothing is disposed of.
    @Test
    func workFinishingFirstHandsItsValueToTheWaiter() async {
        // Arrange
        let activity = Activity.tracked()
        let gate = BlockingGate()
        let disposed = DisposedValues()
        let waiter = activity.root("test.waiter") {
            await AbandonableWork.run("test.work", { () async -> Int in
                await gate.pass()
                return 11
            }, disposingLate: { disposed.record($0) })
        }
        await activity.quiescent()

        // Act
        gate.open()
        let outcome = await waiter.value

        // Assert
        #expect(Self.describe(outcome) == "finished 11")
        #expect(disposed.values.isEmpty)
    }

    /// While the work blocks outside, both tasks are tracked and parked: the waiter at its hand-off, the work at the
    /// external gate; nothing is left running, and both are gone once the work returned.
    @Test
    func blockedWorkAndItsWaiterAreParkedTrackedTasks() async {
        // Arrange
        let activity = Activity.tracked()
        let gate = BlockingGate()
        let waiter = activity.root("test.waiter") {
            await AbandonableWork.run("test.work", { () async -> Int in
                await gate.pass()
                return 3
            }, disposingLate: { _ in })
        }

        // Act
        await activity.quiescent()
        let whileBlocked = activity.snapshot
        gate.open()
        _ = await waiter.value
        await activity.quiescent()
        let afterwards = activity.snapshot

        // Assert
        #expect(whileBlocked.map(Self.describe) == "live 2, running [], parked [test.waiter, test.work], external [test.gate]")
        #expect(afterwards.map(Self.describe) == "live 0, running [], parked [], external []")
    }

    /// The abandoned work counts in the census's `tasks.abandoned` while its blocking call holds it, after its waiter
    /// was cancelled and returned, and leaves the census as it found it once the call returned (backbone 6.4).
    @Test
    func abandonedWorkCountsUntilItsBlockingCallReturns() async throws {
        // Arrange
        let activity = Activity.tracked()
        let census = ResourceCensus(activity: activity)
        let gate = BlockingGate()
        let before = census.snapshot()
        let waiter = activity.root("test.waiter") {
            await AbandonableWork.run("test.work", { () async -> Int in
                await gate.pass()
                return 5
            }, disposingLate: { _ in }, census: census)
        }
        await activity.quiescent()
        waiter.cancel()
        _ = await waiter.value
        let abandoned = census.snapshot()[.live(CensusName("tasks.abandoned"))]

        // Act
        gate.open()
        await activity.quiescent()

        // Assert
        #expect(abandoned == 1)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// A short text of an outcome.
    private static func describe(_ outcome: AbandonableOutcome<Int>) -> String {
        switch outcome {
        case .finished(let value): "finished \(value)"
        case .abandoned: "abandoned"
        }
    }

    /// A short text of an activity's tasks.
    private static func describe(_ snapshot: ActivitySnapshot) -> String {
        let running = snapshot.running.joined(separator: ", ")
        let parked = snapshot.parked.joined(separator: ", ")
        let external = snapshot.external.joined(separator: ", ")
        return "live \(snapshot.live), running [\(running)], parked [\(parked)], external [\(external)]"
    }
}

/// A gate its passer waits at until `open()`, ignoring cancellation as a thread blocked in `flock` does: an external
/// wait (`test.gate`) of the passer's activity.
private final class BlockingGate: Sendable {
    /// The parked passer, or whether the gate is open.
    private let state = Mutex(GateState.closed(waiting: nil))

    /// A closed gate.
    init() {}

    /// Waits until the gate opens; cancellation does not end the wait.
    func pass() async {
        await ExternalWait.wait(on: "test.gate") { (resumer: TrackedResumer<Void, Never>) in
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

/// Whether a `BlockingGate` lets its passer through.
private enum GateState: Sendable {
    /// Closed, with the parked passer if one arrived.
    case closed(waiting: TrackedResumer<Void, Never>?)
    /// Open.
    case open
}

/// The values a disposal received.
private final class DisposedValues: Sendable {
    /// The values, in order.
    private let received = Mutex<[Int]>([])

    /// None yet.
    init() {}

    /// The values so far.
    var values: [Int] {
        received.withLock { $0 }
    }

    /// Records a disposed value.
    func record(_ value: Int) {
        received.withLock { $0.append(value) }
    }
}
