internal import Synchronization

/// Wakes requests waiting in admission when the coordinator's state changes (path, pauses, breakers,
/// epochs), so a wait ends as soon as its gate may have opened instead of at a polling interval.
///
/// A generation counter makes wakeups impossible to lose: a waiter reads the generation, checks its gates,
/// and waits only while the generation is still the one it read.
final class ChangeSignal: Sendable {
    /// The generation and the parked waiters.
    private let state = Mutex(SignalState())

    /// A signal at generation 0.
    init() {}

    /// The current generation.
    var generation: Int {
        state.withLock { $0.generation }
    }

    /// Wakes every waiter.
    func notify() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.generation += 1
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume() }
    }

    /// Returns once the generation is past `generation`, or when the task is cancelled.
    func wait(since generation: Int) async {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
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
private struct SignalState {
    /// Advances on every notification.
    var generation = 0
    /// The last ticket issued.
    var nextTicket = 0
    /// Parked waiters by ticket.
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Tickets cancelled before they parked.
    var cancelled: Set<Int> = []
}

/// A fan-out of values to any number of `AsyncStream` subscribers (connectivity changes, epoch advances);
/// each subscriber buffers only the newest values it has not read.
final class Broadcaster<Value: Sendable>: Sendable {
    /// Subscribers by number.
    private let subscribers = Mutex(BroadcastState<Value>())

    /// A broadcaster without subscribers.
    init() {}

    /// A new subscription.
    func subscribe() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(16))
        let id = subscribers.withLock { state -> Int in
            state.nextID += 1
            state.continuations[state.nextID] = continuation
            return state.nextID
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.continuations.removeValue(forKey: id) }
        }
        return stream
    }

    /// Sends `value` to every subscriber.
    func publish(_ value: Value) {
        let continuations = subscribers.withLock { Array($0.continuations.values) }
        continuations.forEach { $0.yield(value) }
    }
}

/// The subscribers of a broadcaster.
private struct BroadcastState<Value: Sendable> {
    /// The last number issued.
    var nextID = 0
    /// Open subscriptions.
    var continuations: [Int: AsyncStream<Value>.Continuation] = [:]
}
