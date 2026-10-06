internal import Synchronization

/// Wakes `VerificationDeadlines` when a flow may have changed (a `trust` commit) or the homeserver's time became
/// known, so its wait ends as soon as the next deadline may have moved instead of at a polling interval.
///
/// A generation counter makes wakeups impossible to lose: the timer reads the generation, decides, and waits
/// only while the generation is still the one it read.
final class DeadlineSignal: Sendable {
    /// The generation and the parked waiters.
    private let state = Mutex(DeadlineSignalState())

    /// A signal at generation 0.
    init() {}

    /// The current generation.
    var generation: Int {
        state.withLock { $0.generation }
    }

    /// Advances the generation and wakes every waiter.
    func notify() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.generation &+= 1
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume() }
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
private struct DeadlineSignalState {
    /// Advances on every notification.
    var generation = 0
    /// The last ticket issued.
    var nextTicket = 0
    /// Parked waiters by ticket.
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Tickets cancelled before they parked.
    var cancelled: Set<Int> = []
}
