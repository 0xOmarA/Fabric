internal import FabricCore
internal import Synchronization

/// Delivery of values to every live subscriber without blocking the sender: the custodian's late-answer
/// announcements (EI 1.6: an account waiting for its key retries "when the outstanding call returns"), the
/// custody mirror's state changes (EI 1.7: a send shows `waiting(.custodyMirrorWritable)` while the mirror is
/// unavailable) and a sealing key's availability changes (a token read waiting through a locked keychain
/// resumes on unlock, EI 1.10).
///
/// Each subscriber gets every value sent after it subscribed, buffered up to the newest 16; a subscriber that
/// stops iterating is removed when its stream terminates. The streams are `TrackedStream`s (backbone 3.7): a tracked
/// subscriber waiting for the next value is parked, so a manual clock sees it idle.
final class Broadcast<Value: Sendable>: Sendable {
    /// The live subscribers by number, and the next number.
    private let state = Mutex(Subscribers<Value>())

    /// No subscribers yet.
    init() {}

    /// The live subscribers (tests and diagnostics).
    var subscriberCount: Int {
        state.withLock { $0.byNumber.count }
    }

    /// A stream of the values sent from now on.
    func subscribe() -> TrackedStream<Value> {
        let pair = TrackedStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let continuation = pair.continuation
        let number = state.withLock { state -> Int in
            state.next += 1
            state.byNumber[state.next] = continuation
            return state.next
        }
        continuation.onTermination = { [weak self] _ in
            self?.remove(number)
        }
        return pair.stream
    }

    /// Sends `value` to every subscriber.
    func send(_ value: Value) {
        let continuations = state.withLock { Array($0.byNumber.values) }
        continuations.forEach { $0.yield(value) }
    }

    /// Forgets one subscriber.
    private func remove(_ number: Int) {
        _ = state.withLock { $0.byNumber.removeValue(forKey: number) }
    }
}

/// The subscribers of a `Broadcast`.
private struct Subscribers<Value: Sendable> {
    /// The continuation of each live stream.
    var byNumber: [Int: TrackedStream<Value>.Continuation] = [:]
    /// The last number handed out.
    var next = 0
}
