package import FabricAPI
internal import FabricCore
internal import Synchronization

/// At most four image decodes at once (ES 1.5.4), the waiting ones admitted by priority and then recency, so
/// the cells the user just scrolled to decode before the ones scrolled past.
///
/// A lock rather than an actor, because a waiter whose task is cancelled must leave the queue from the
/// synchronous cancellation handler. A queued waiter parks as a tracked wait, woken by the decode that leaves or by its
/// own cancellation (backbone 3.7).
///
/// ```swift
/// guard await gate.enter(.visible) == .admitted else { throw CancellationError() }
/// defer { gate.leave() }
/// ```
package final class DecodeGate: Sendable {
    /// The number of decodes allowed at once.
    package let limit: Int
    /// Running count and waiters.
    private let state = Mutex(GateState())

    /// A gate admitting `limit` decodes at once (ES 1.5.4: four).
    package init(limit: Int = 4) {
        self.limit = max(limit, 1)
    }

    /// Waits for a slot; `.cancelled` when the task is cancelled while it waits. Every `.admitted` must be
    /// followed by one `leave()`.
    package func enter(_ priority: RequestPriority) async -> GateEntry {
        let admission = state.withLock { state -> GateAdmission in
            guard state.running >= limit else {
                state.running += 1
                return .immediate
            }
            state.nextTicket &+= 1
            state.pending.insert(state.nextTicket)
            return .queued(state.nextTicket)
        }
        guard case .queued(let ticket) = admission else {
            return .admitted
        }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<GateEntry, Never>) in
                let early = state.withLock { state -> Bool in
                    guard state.cancelledEarly.remove(ticket) == nil else {
                        state.pending.remove(ticket)
                        return true
                    }
                    state.waiters[ticket] = GateWaiter(priority: priority, resumer: resumer)
                    return false
                }
                if early {
                    resumer.resume(returning: .cancelled)
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> GateWaiter? in
                if let waiter = state.waiters.removeValue(forKey: ticket) {
                    state.pending.remove(ticket)
                    return waiter
                }
                if state.pending.contains(ticket) {
                    state.cancelledEarly.insert(ticket)
                }
                return nil
            }
            waiter?.resumer.resume(returning: .cancelled)
        }
    }

    /// Gives a slot back, admitting the waiter with the highest priority, the most recent among equals.
    package func leave() {
        let next = state.withLock { state -> GateWaiter? in
            let chosen = state.waiters.max { left, right in
                (left.value.priority, left.key) < (right.value.priority, right.key)
            }
            guard let chosen else {
                state.running = max(state.running - 1, 0)
                return nil
            }
            state.waiters.removeValue(forKey: chosen.key)
            state.pending.remove(chosen.key)
            return chosen.value
        }
        next?.resumer.resume(returning: .admitted)
    }

    /// The decodes running now.
    package var running: Int {
        state.withLock { $0.running }
    }

    /// The decodes waiting now.
    package var waiting: Int {
        state.withLock { $0.waiters.count }
    }
}

/// The outcome of waiting at the gate.
package enum GateEntry: Sendable, Hashable {
    /// A slot is held; call `leave()` when done.
    case admitted
    /// The task was cancelled while waiting; no slot is held.
    case cancelled
}

/// How an `enter` call was admitted.
private enum GateAdmission {
    /// A slot was free.
    case immediate
    /// It waits under this ticket.
    case queued(UInt64)
}

/// The gate's state.
private struct GateState {
    /// Decodes holding a slot.
    var running = 0
    /// The last ticket handed out; later tickets are more recent.
    var nextTicket: UInt64 = 0
    /// Tickets queued and not yet admitted or cancelled.
    var pending: Set<UInt64> = []
    /// Parked waiters by ticket.
    var waiters: [UInt64: GateWaiter] = [:]
    /// Tickets cancelled before their waiter parked.
    var cancelledEarly: Set<UInt64> = []
}

/// One parked waiter.
private struct GateWaiter {
    /// Its priority.
    let priority: RequestPriority
    /// Resumed with the outcome.
    let resumer: TrackedResumer<GateEntry, Never>
}
