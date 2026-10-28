package import FabricCore
internal import Synchronization

/// A fan-out of values to any number of subscribers whose waits are tracked waits (backbone 3.7, CR-W13-19): each
/// `subscribe()` returns its own `TrackedStream`, so a loop parked on one is idle for a manual clock's `settle()` and a
/// `publish` counts it busy again before it runs.
///
/// Process signals (`ProcessSignals.incoming()`) and the intent engine's conditions (`WorkConditions.events()`) are
/// handed out through it. A subscriber whose stream ends (its consumer cancelled or released it) is removed by the
/// stream's termination handler, so no task cleans up. Values reach the subscribers in subscription order.
///
/// ```swift
/// let signals = TrackedFanOut<ProcessSignal>()
/// let stream = signals.subscribe()
/// signals.publish(.accountsChanged)
/// ```
package final class TrackedFanOut<Value: Sendable>: Sendable {
    /// The live subscribers and the last number handed out.
    private let state = Mutex(FanOutState<Value>())
    /// What each subscriber keeps while it is busy.
    private let buffering: TrackedStreamBuffering

    /// A fan-out whose subscribers each keep `buffering` of the values they have not read yet.
    package init(buffering: TrackedStreamBuffering) {
        self.buffering = buffering
    }

    /// The number of live subscriptions (tests and diagnostics).
    package var subscriberCount: Int {
        state.withLock { $0.subscribers.count }
    }

    /// A new subscription, which receives every value published after this call. A fan-out that was finished hands out
    /// a stream that has already ended.
    package func subscribe() -> TrackedStream<Value> {
        let pair = TrackedStream<Value>.makeStream(bufferingPolicy: buffering)
        let number = state.withLock { state -> Int? in
            guard !state.finished else {
                return nil
            }
            state.next += 1
            state.subscribers[state.next] = pair.continuation
            return state.next
        }
        guard let number else {
            pair.continuation.finish()
            return pair.stream
        }
        pair.continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: number) }
        }
        return pair.stream
    }

    /// Sends `value` to every subscriber, oldest subscription first.
    package func publish(_ value: Value) {
        let continuations = state.withLock { $0.ordered }
        for continuation in continuations {
            continuation.yield(value)
        }
    }

    /// Ends every subscription; later subscriptions end at once.
    package func finish() {
        let continuations = state.withLock { state -> [TrackedStream<Value>.Continuation] in
            let all = state.ordered
            state.subscribers = [:]
            state.finished = true
            return all
        }
        for continuation in continuations {
            continuation.finish()
        }
    }
}

/// A stream with nothing to deliver, for a source that never produces anything (a role that receives no signals, a
/// double whose events never come).
extension TrackedStream {
    /// A stream that has already ended: its consumer reads `nil` at once.
    package static func ended() -> TrackedStream<Element> {
        let pair = makeStream()
        pair.continuation.finish()
        return pair.stream
    }
}

/// The mutable part of a `TrackedFanOut`.
private struct FanOutState<Value: Sendable>: Sendable {
    /// The live subscribers by number, in subscription order of their numbers.
    var subscribers: [Int: TrackedStream<Value>.Continuation] = [:]
    /// The last number handed out.
    var next = 0
    /// Whether `finish()` ended the fan-out.
    var finished = false

    /// The live subscribers, oldest first.
    var ordered: [TrackedStream<Value>.Continuation] {
        subscribers.sorted { $0.key < $1.key }.map(\.value)
    }
}
