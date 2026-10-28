import FabricCore
internal import Synchronization

/// A one-shot event a test waits for: the code under test (or a double it calls) opens it once, and every wait before or
/// after that returns (docs/TESTING.md 2, "wait on events").
///
/// It replaces "poll until a flag is set" and "sleep, then look": a waiter is resumed by `open()` itself, so it never
/// returns early and never needs a deadline. The wait is a tracked wait, so a tracked task waiting here is idle and a
/// manual clock's `settle()` does not wait for it.
///
/// ```swift
/// let reached = EventLatch()
/// let double = ScriptedGateway(onSubmit: { reached.open() })
/// await reached.wait()
/// ```
package final class EventLatch: Sendable {
    /// Whether the latch is open, and its waiters while it is not.
    private let core = LatchCore()

    /// A closed latch.
    package init() {}

    /// Whether `open()` has been called.
    package var isOpen: Bool {
        core.isOpen
    }

    /// Opens the latch for good and resumes every waiter, oldest first. Opening an open latch does nothing.
    package func open() {
        core.open(counting: nil)
    }

    /// Returns `.opened` once the latch is open (at once when it already is), or `.cancelled` when the calling task is
    /// cancelled first.
    @discardableResult
    package func wait() async -> LatchWake {
        await core.park(counting: nil)
    }
}

/// A gate the code under test stops at until the test opens it, with no clock involved: it holds a writer, a send or a
/// commit at an exact point while the test looks at the state around it, and lets it go when the test says so
/// (docs/TESTING.md 2, P-LATENCY-UI's held writer).
///
/// A gate built on a sleep or a deadline lets the held work go on a timer, so what the test sees depends on the machine;
/// this one opens only on `open()`. Passing it is a tracked wait, so a tracked task held here is idle: `settle()`
/// returns while it is held, and `untilHeld(atLeast:)` resumes when the n-th task reaches it.
///
/// ```swift
/// let writer = ClockFreeLatch()
/// let store = Store(beforeCommit: { await writer.pass() })
/// submitTenMessages()
/// await writer.untilHeld(atLeast: 1)
/// // ... assert the echoes ...
/// writer.open()
/// ```
package final class ClockFreeLatch: Sendable {
    /// Whether the gate is open, and the tasks held while it is not.
    private let core = LatchCore()
    /// Tasks that reached the gate since it was made, held or not.
    private let arrivals = CountWaiters()
    /// Tasks held at the gate now.
    private let holding = CountWaiters()

    /// A closed gate.
    package init() {}

    /// Whether the gate lets tasks through.
    package var isOpen: Bool {
        core.isOpen
    }

    /// Tasks that reached the gate since it was made.
    package var arrivalCount: Int {
        arrivals.count
    }

    /// Tasks held at the gate now.
    package var heldCount: Int {
        holding.count
    }

    /// Parks the calling task while the gate is closed; returns `.opened` once it is open (at once when it already is),
    /// or `.cancelled` when the task is cancelled first, which lets it go without opening the gate.
    @discardableResult
    package func pass() async -> LatchWake {
        arrivals.increment()
        return await core.park(counting: holding)
    }

    /// Returns once at least `count` tasks are held at the gate, or the calling task is cancelled.
    @discardableResult
    package func untilHeld(atLeast count: Int) async -> CountWait {
        await holding.wait(atLeast: count)
    }

    /// Returns once at least `count` tasks reached the gate since it was made, held or let through.
    @discardableResult
    package func untilArrivals(atLeast count: Int) async -> CountWait {
        await arrivals.wait(atLeast: count)
    }

    /// Opens the gate: every held task goes on, oldest first, and later passes go straight through.
    package func open() {
        core.open(counting: holding)
    }

    /// Closes the gate again, so the next pass is held. Closing a closed gate does nothing.
    package func close() {
        core.close()
    }
}

/// How a wait at a latch ended.
package enum LatchWake: Sendable, Equatable {
    /// The latch was opened.
    case opened
    /// The waiting task was cancelled first.
    case cancelled
}

/// The gate both latches are built on: open, or closed with the tasks parked at it.
private final class LatchCore: Sendable {
    /// The gate and its ticket counter.
    private let state = Mutex(LatchState())

    /// A closed gate.
    init() {}

    /// Whether the gate is open.
    var isOpen: Bool {
        state.withLock { $0.isOpen }
    }

    /// Parks the calling task while the gate is closed, stating the number of parked tasks to `holding` when given.
    func park(counting holding: CountWaiters?) async -> LatchWake {
        let ticket = state.withLock { state in
            state.lastTicket += 1
            return state.lastTicket
        }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<LatchWake, Never>) in
                let now = state.withLock { state -> LatchWake? in
                    switch state.gate {
                    case .open:
                        return .opened
                    case .closed(var held):
                        if Task.isCancelled {
                            return .cancelled
                        }
                        held[ticket] = resumer
                        state.gate = .closed(held)
                        holding?.update(to: held.count)
                        return nil
                    }
                }
                if let now {
                    resumer.resume(returning: now)
                }
            }
        } onCancel: {
            let resumer = state.withLock { state -> TrackedResumer<LatchWake, Never>? in
                guard case .closed(var held) = state.gate, let resumer = held.removeValue(forKey: ticket) else {
                    return nil
                }
                state.gate = .closed(held)
                holding?.update(to: held.count)
                return resumer
            }
            resumer?.resume(returning: .cancelled)
        }
    }

    /// Opens the gate and resumes the tasks it held, oldest first, stating zero held tasks to `holding` when given.
    func open(counting holding: CountWaiters?) {
        let released = state.withLock { state in
            let released = state.open()
            holding?.update(to: 0)
            return released
        }
        released.forEach { $0.resume(returning: .opened) }
    }

    /// Closes an open gate.
    func close() {
        state.withLock { $0.close() }
    }
}

/// A latch's gate and its ticket counter.
private struct LatchState {
    /// Open, or closed with the waiters it holds.
    var gate = LatchGate.closed([:])
    /// The last ticket handed out.
    var lastTicket = 0

    /// Whether the gate is open.
    var isOpen: Bool {
        switch gate {
        case .open: true
        case .closed: false
        }
    }

    /// Opens the gate and returns the waiters it held, oldest first.
    mutating func open() -> [TrackedResumer<LatchWake, Never>] {
        defer { gate = .open }
        switch gate {
        case .open: return []
        case .closed(let held): return held.sorted { $0.key < $1.key }.map(\.value)
        }
    }

    /// Closes an open gate; a closed gate keeps what it holds.
    mutating func close() {
        if case .open = gate {
            gate = .closed([:])
        }
    }
}

/// Whether a latch lets waiters through.
private enum LatchGate {
    /// Waits return at once.
    case open
    /// Waiters park, by ticket, until it opens.
    case closed([Int: TrackedResumer<LatchWake, Never>])
}
