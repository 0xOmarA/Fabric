import FabricCore
import FabricRuntime
import Synchronization
import Testing

/// Work that ignores cancellation, run abandonable (backbone 3.3, PN 1.13): a cancelled waiter returns at once while
/// the work still blocks, and the value the work returns afterwards goes to the disposal, never to the waiter. A
/// waiter that does not return is ended by the time limit, which opens the gate.
struct AbandonableWorkTests {
    /// The work blocks on a gate that ignores cancellation; its waiter is cancelled and returns `abandoned` while the
    /// work still blocks; once the gate opens, the work's value is disposed of.
    @Test(.timeLimit(.minutes(1)))
    func cancelledWaiterReturnsWhileWorkBlocksAndLateValueIsDisposed() async {
        // Arrange
        let gate = BlockingGate()
        let disposed = DisposedValues()
        let waiter = Task {
            await AbandonableWork.run({ () async -> Int in
                await gate.pass()
                return 7
            }, disposingLate: { disposed.record($0) })
        }
        await gate.waitUntilBlocked()

        // Act
        waiter.cancel()
        let outcome = await withTaskCancellationHandler {
            await waiter.value
        } onCancel: {
            gate.open()
        }
        let disposedWhileBlocked = disposed.values
        gate.open()
        await disposed.waitForValue()

        // Assert
        #expect(Self.describe(outcome) == "abandoned")
        #expect(disposedWhileBlocked.isEmpty)
        #expect(disposed.values == [7])
    }

    /// The work returns while its waiter waits: the waiter gets the value and nothing is disposed of.
    @Test(.timeLimit(.minutes(1)))
    func workFinishingFirstHandsItsValueToTheWaiter() async {
        // Arrange
        let gate = BlockingGate()
        let disposed = DisposedValues()
        let waiter = Task {
            await AbandonableWork.run({ () async -> Int in
                await gate.pass()
                return 11
            }, disposingLate: { disposed.record($0) })
        }
        await gate.waitUntilBlocked()

        // Act
        gate.open()
        let outcome = await waiter.value

        // Assert
        #expect(Self.describe(outcome) == "finished 11")
        #expect(disposed.values.isEmpty)
    }

    /// A short text of an outcome.
    private static func describe(_ outcome: AbandonableOutcome<Int>) -> String {
        switch outcome {
        case .finished(let value): "finished \(value)"
        case .abandoned: "abandoned"
        }
    }
}

/// A gate its passer waits at until `open()`, ignoring cancellation as a thread blocked in `flock` does.
private final class BlockingGate: Sendable {
    /// The parked passer, or whether the gate is open.
    private let state = Mutex(GateState.closed(waiting: nil))
    /// Woken when a passer parks.
    private let blocked = WakeSignal()

    /// A closed gate.
    init() {}

    /// Waits until the gate opens; cancellation does not end the wait.
    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open = state.withLock { state -> Bool in
                guard case .closed = state else {
                    return true
                }
                state = .closed(waiting: continuation)
                return false
            }
            if open {
                continuation.resume()
            } else {
                blocked.notify()
            }
        }
    }

    /// Returns once a passer waits at the gate.
    func waitUntilBlocked() async {
        while !isBlocked {
            let generation = blocked.generation
            if isBlocked {
                return
            }
            await blocked.wait(since: generation)
        }
    }

    /// Opens the gate and lets the waiting passer through.
    func open() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard case .closed(let waiting) = state else {
                return nil
            }
            state = .open
            return waiting
        }
        waiting?.resume()
    }

    /// Whether a passer waits.
    private var isBlocked: Bool {
        state.withLock { state in
            if case .closed(.some) = state {
                return true
            }
            return false
        }
    }
}

/// Whether a `BlockingGate` lets its passer through.
private enum GateState: Sendable {
    /// Closed, with the parked passer if one arrived.
    case closed(waiting: CheckedContinuation<Void, Never>?)
    /// Open.
    case open
}

/// The values a disposal received.
private final class DisposedValues: Sendable {
    /// The values, in order.
    private let received = Mutex<[Int]>([])
    /// Woken by each value.
    private let arrived = WakeSignal()

    /// None yet.
    init() {}

    /// The values so far.
    var values: [Int] {
        received.withLock { $0 }
    }

    /// Records a disposed value.
    func record(_ value: Int) {
        received.withLock { $0.append(value) }
        arrived.notify()
    }

    /// Returns once a value was disposed of.
    func waitForValue() async {
        while values.isEmpty {
            let generation = arrived.generation
            if !values.isEmpty {
                return
            }
            await arrived.wait(since: generation)
        }
    }
}
