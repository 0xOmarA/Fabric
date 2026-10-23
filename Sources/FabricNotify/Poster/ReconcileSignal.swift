package import FabricStore
internal import Synchronization

/// The wakeup of a reconciler's loop: a generation counter that every trigger advances (a committed ledger change,
/// wake, activation, a presenter retry) and that the loop waits past.
///
/// A trigger that arrives while a pass runs advances the generation, so the loop's next wait returns at once and no
/// trigger is lost; triggers that arrive together cost one pass.
///
/// Committed ledger changes reach it through `absorb(_:)`, which takes the subscription's records and advances the
/// generation in one step under the signal's lock, and only when it took any: a wakeup the feed buffered for records
/// an earlier absorb already took costs no pass, and `isQuiet(since:absorbing:)` can tell a reconciler with nothing to
/// do from one whose commit the feed has delivered and the loop not yet heard of (PN 4.4 `reconciler` line, PN-S4).
///
/// ```swift
/// for await _ in subscription.wakeups { signal.absorb(subscription) }
/// ```
package final class ReconcileSignal: Sendable {
    /// The generation and the parked waiters.
    private let state = Mutex(ReconcileSignalState())

    /// A signal at generation 0.
    package init() {}

    /// The current generation.
    package var generation: Int {
        state.withLock { $0.generation }
    }

    /// Advances the generation and wakes every waiter.
    func notify() {
        let waiters = state.withLock { state in state.advance() }
        waiters.forEach { $0.resume() }
    }

    /// Takes the records `subscription` holds and advances the generation when there were any, both under the
    /// signal's lock, so no reader of the signal sees the records gone and the generation not yet advanced.
    package func absorb(_ subscription: ChangeSubscription) {
        let waiters = state.withLock { state in subscription.drain().isEmpty ? [] : state.advance() }
        waiters.forEach { $0.resume() }
    }

    /// Whether nothing was signalled past `generation`: no trigger advanced it and `subscription` holds no record.
    /// Records it holds are absorbed here, as the feed's next wakeup would, so the answer for them is `false` whether
    /// or not the reconciler's feed task has run since they were delivered.
    package func isQuiet(since generation: Int, absorbing subscription: ChangeSubscription) -> Bool {
        absorb(subscription)
        return self.generation == generation
    }

    /// Returns once the generation is past `generation`, or when the task is cancelled.
    func wait(since generation: Int) async {
        let ticket = state.withLock { state -> Int in
            state.nextTicket &+= 1
            return state.nextTicket
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    guard state.generation == generation, !state.cancelled.contains(ticket) else {
                        state.cancelled.remove(ticket)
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

/// The mutable part of a signal.
private struct ReconcileSignalState {
    /// Advances on every notification.
    var generation = 0
    /// The last ticket issued.
    var nextTicket = 0
    /// Parked waiters by ticket.
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Tickets cancelled before they parked.
    var cancelled: Set<Int> = []

    /// Advances the generation and hands back every parked waiter, to be resumed outside the lock.
    mutating func advance() -> [CheckedContinuation<Void, Never>] {
        generation &+= 1
        defer { waiters = [:] }
        return Array(waiters.values)
    }
}
