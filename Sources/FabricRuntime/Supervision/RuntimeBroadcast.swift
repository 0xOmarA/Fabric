internal import Foundation
internal import Synchronization

/// A fan-out of values to any number of subscribers: each `subscribe()` returns its own stream, and a subscriber
/// that stops iterating is removed synchronously by its stream's termination handler, so no task is needed to clean
/// up (lint L8 keeps task roots to a few files).
///
/// ```swift
/// let paths = RuntimeBroadcast<PathAvailability>()
/// let stream = paths.subscribe()
/// paths.publish(.unsatisfied)
/// ```
package final class RuntimeBroadcast<Value: Sendable>: Sendable {
    /// Continuations by subscriber.
    private let subscribers = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])
    /// How many values each subscriber buffers before dropping the oldest.
    private let buffer: Int

    /// A broadcast whose subscribers each buffer the newest `buffer` values.
    package init(buffer: Int = 64) {
        self.buffer = buffer
    }

    /// A new subscription, which receives every value published after this call.
    package func subscribe() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(max(buffer, 1)))
        let id = UUID()
        subscribers.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.subscribers.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    /// Sends `value` to every subscriber.
    package func publish(_ value: Value) {
        let continuations = subscribers.withLock { Array($0.values) }
        for continuation in continuations {
            continuation.yield(value)
        }
    }

    /// Ends every subscription.
    package func finish() {
        let continuations = subscribers.withLock { subscribers -> [AsyncStream<Value>.Continuation] in
            let all = Array(subscribers.values)
            subscribers = [:]
            return all
        }
        for continuation in continuations {
            continuation.finish()
        }
    }
}
