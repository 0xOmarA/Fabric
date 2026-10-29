import FabricCore
internal import Synchronization

/// A fan-out of values to any number of `TrackedStream` subscribers (connectivity changes, epoch advances); each
/// subscriber buffers only the newest values it has not read.
///
/// The streams are tracked (backbone 3.7, CR-W13-19): a subscriber parked with nothing to read is idle, and a
/// publication counts it busy before it resumes, so a manual clock sees quiescence while subscribers wait.
final class Broadcaster<Value: Sendable>: Sendable {
    /// Subscribers by number.
    private let subscribers = Mutex(BroadcastState<Value>())

    /// A broadcaster without subscribers.
    init() {}

    /// A new subscription.
    func subscribe() -> TrackedStream<Value> {
        let pair = TrackedStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let id = subscribers.withLock { state -> Int in
            state.nextID += 1
            state.continuations[state.nextID] = pair.continuation
            return state.nextID
        }
        pair.continuation.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.continuations.removeValue(forKey: id) }
        }
        return pair.stream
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
    var continuations: [Int: TrackedStream<Value>.Continuation] = [:]
}
