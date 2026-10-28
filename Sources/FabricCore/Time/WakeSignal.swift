internal import Synchronization

/// A level-triggered wakeup with a generation counter: a waiter that read generation `g` returns as soon as any
/// `notify()` happened after `g`, even one that came before it started waiting, so a change between a pass and its
/// wait is never lost.
///
/// The runtime's timer loops (`ReceiptGateDriver`, `LedgerDeadlines`, the watchdog) pass, read the generation, and
/// wait for the next change or their own deadline, whichever comes first (`OpenedClock.wait(until:or:since:)`).
///
/// The wait is a tracked wait (backbone 3.7, CR-W13-19): a tracked waiter parks once it is registered, and `notify()`
/// and the waiter's cancellation count it busy again inside the critical section that takes it, before resuming it. A
/// waiter whose generation has already moved never parks. Moved from FabricRuntime/Supervision to FabricCore so every
/// module's loops share it.
///
/// ```swift
/// let generation = signal.generation
/// pass()
/// await signal.wait(since: generation)
/// ```
package final class WakeSignal: Sendable {
    /// The generation and the parked waiters.
    private let state = Mutex(WakeState())

    /// A signal at generation 0.
    package init() {}

    /// The current generation.
    package var generation: Int {
        state.withLock { $0.generation }
    }

    /// Waiters parked now (diagnostics and tests: a finished loop leaves none behind).
    package var waiterCount: Int {
        state.withLock { $0.waiters.count }
    }

    /// Advances the generation and wakes every waiter.
    package func notify() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.generation += 1
            let waiting = state.waiters.values.sorted { $0.ticket < $1.ticket }
            state.waiters = [:]
            waiting.forEach { $0.token?.unpark() }
            return waiting.map(\.continuation)
        }
        waiters.forEach { $0.resume() }
    }

    /// Returns once the generation is past `generation`, or the calling task is cancelled.
    package func wait(since generation: Int) async {
        let token = ParkToken.current
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    let cancelledFirst = state.cancelled.remove(ticket) != nil
                    if state.generation != generation || cancelledFirst {
                        return true
                    }
                    state.waiters[ticket] = WakeWaiter(ticket: ticket, continuation: continuation, token: token)
                    token?.park()
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                guard let waiter = state.waiters.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                waiter.token?.unpark()
                return waiter.continuation
            }
            waiter?.resume()
        }
        // A cancellation that arrives after the wait ended (woken by `notify()`, or the generation had moved) finds no
        // waiter and records the ticket; the handler has finished once `withTaskCancellationHandler` returns, so
        // dropping the ticket here keeps `cancelled` from growing by one per such race.
        state.withLock { _ = $0.cancelled.remove(ticket) }
    }
}

/// The signal's mutable state.
private struct WakeState {
    /// Advanced by every `notify()`.
    var generation = 0
    /// Waiters by ticket.
    var waiters: [Int: WakeWaiter] = [:]
    /// Tickets whose task was cancelled before they parked.
    var cancelled: Set<Int> = []
    /// The last ticket handed out.
    var nextTicket = 0
}

/// One parked waiter.
private struct WakeWaiter {
    /// The order it started waiting in.
    let ticket: Int
    /// Resumed by `notify()` or the cancellation.
    let continuation: CheckedContinuation<Void, Never>
    /// The waiter's tracked slot.
    let token: ParkToken?
}
