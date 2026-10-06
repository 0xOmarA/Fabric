internal import Synchronization

/// A level-triggered wakeup with a generation counter: a waiter that read generation `g` returns as soon as any
/// `notify()` happened after `g`, even one that came before it started waiting, so a change between a pass and its
/// wait is never lost.
///
/// The runtime's timer loops (`ReceiptGateDriver`, `LedgerDeadlines`, the watchdog) pass, read the generation, and
/// wait for the next change or their own deadline, whichever comes first.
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

    /// Advances the generation and wakes every waiter.
    package func notify() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.generation += 1
            let waiting = Array(state.waiters.values)
            state.waiters = [:]
            return waiting
        }
        waiters.forEach { $0.resume() }
    }

    /// Returns once the generation is past `generation`, or the calling task is cancelled.
    package func wait(since generation: Int) async {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if state.generation != generation || state.cancelled.remove(ticket) != nil {
                        return true
                    }
                    state.waiters[ticket] = continuation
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
                return waiter
            }
            waiter?.resume()
        }
    }
}

/// The signal's mutable state.
private struct WakeState {
    /// Advanced by every `notify()`.
    var generation = 0
    /// Waiters by ticket.
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Tickets whose task was cancelled before they parked.
    var cancelled: Set<Int> = []
    /// The last ticket handed out.
    var nextTicket = 0
}
