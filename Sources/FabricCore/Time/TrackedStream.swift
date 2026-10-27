internal import Synchronization

/// An `AsyncStream` whose consumer's wait is a tracked wait (backbone 3.7, CR-W13-19): a tracked consumer parked with no
/// element is idle, and `yield` counts it busy again, inside the critical section that hands it the element, before
/// resuming it. A loop that reads change notifications, mailbox commands or wakeups from one therefore lets a manual
/// clock see quiescence, and the element's work is counted until the loop parks again.
///
/// The shape follows `AsyncStream`: the same buffering policies, `finish()`, `onTermination`, and the consumer's
/// cancellation (or the release of every copy of the stream) terminates it with `.cancelled`. Several consumers may wait
/// at once; each element goes to the one that has waited longest, and a termination ends every one of them.
///
/// ```swift
/// let changes = TrackedStream<Change>.makeStream(bufferingPolicy: .bufferingNewest(1))
/// changes.continuation.yield(.rooms)
/// for await change in changes.stream { await apply(change) }
/// ```
package struct TrackedStream<Element: Sendable>: AsyncSequence, Sendable {
    /// The consumer's hold on the storage; releasing the last copy terminates the stream.
    private let lifetime: ConsumerLifetime<Element>

    /// A stream over `storage`.
    private init(storage: TrackedStreamStorage<Element>) {
        lifetime = ConsumerLifetime(storage: storage)
    }

    /// A new stream and the continuation that feeds it.
    package static func makeStream(
        of elementType: Element.Type = Element.self, bufferingPolicy: TrackedStreamBuffering = .unbounded
    ) -> TrackedStreamPair<Element> {
        let storage = TrackedStreamStorage<Element>(policy: bufferingPolicy)
        return TrackedStreamPair(stream: TrackedStream(storage: storage), continuation: Continuation(storage: storage))
    }

    /// An iterator over the stream's elements.
    package func makeAsyncIterator() -> Iterator {
        Iterator(stream: self)
    }

    /// Reads the stream's elements; `nil` once the stream finished and its buffer is empty, or once it was terminated.
    package struct Iterator: AsyncIteratorProtocol {
        /// The stream read, which keeps it alive while iterating.
        private let stream: TrackedStream

        /// An iterator over `stream`.
        fileprivate init(stream: TrackedStream) {
            self.stream = stream
        }

        /// The next element: a buffered one at once, otherwise a tracked wait for the next `yield`, `finish()` or the
        /// calling task's cancellation.
        package mutating func next() async -> Element? {
            await stream.lifetime.storage.next()
        }
    }

    /// Feeds a `TrackedStream`.
    package struct Continuation: Sendable {
        /// The stream's storage.
        private let storage: TrackedStreamStorage<Element>

        /// The continuation of `storage`.
        fileprivate init(storage: TrackedStreamStorage<Element>) {
            self.storage = storage
        }

        /// Hands `element` to the longest-waiting consumer, counting it busy first, or buffers it under the policy.
        @discardableResult
        package func yield(_ element: Element) -> TrackedStreamYield<Element> {
            storage.yield(element)
        }

        /// Ends the stream: consumers read what is buffered, then `nil`.
        package func finish() {
            storage.finish()
        }

        /// Runs once when the stream finishes or is terminated; set after that, it runs at once.
        package var onTermination: (@Sendable (TrackedStreamTermination) -> Void)? {
            get { storage.terminationHandler }
            nonmutating set { storage.setTerminationHandler(newValue) }
        }
    }
}

/// A new `TrackedStream` and its continuation.
package struct TrackedStreamPair<Element: Sendable>: Sendable {
    /// The consumer side.
    package let stream: TrackedStream<Element>
    /// The producer side.
    package let continuation: TrackedStream<Element>.Continuation
}

/// How many unread elements a `TrackedStream` keeps (as `AsyncStream`'s policies).
package enum TrackedStreamBuffering: Sendable, Equatable {
    /// Every element.
    case unbounded
    /// The oldest elements up to the limit; a later element is dropped.
    case bufferingOldest(Int)
    /// The newest elements up to the limit; the oldest is dropped to make room.
    case bufferingNewest(Int)
}

/// What one `yield` did.
package enum TrackedStreamYield<Element: Sendable>: Sendable {
    /// Handed to a consumer or buffered.
    case enqueued
    /// The buffer was full: this element (oldest-first policy) or the oldest buffered one (newest-first policy) was
    /// dropped.
    case dropped(Element)
    /// The stream had finished or was terminated; the element was dropped.
    case terminated
}

/// Two yields compare equal when they did the same with equal elements.
extension TrackedStreamYield: Equatable where Element: Equatable {}

/// Why a `TrackedStream` ended.
package enum TrackedStreamTermination: Sendable, Equatable {
    /// The producer finished it.
    case finished
    /// The consumer was cancelled or released the stream.
    case cancelled
}

/// The consumer's hold on a stream's storage: its release terminates the stream, as releasing an `AsyncStream` does.
private final class ConsumerLifetime<Element: Sendable>: Sendable {
    /// The storage held.
    let storage: TrackedStreamStorage<Element>

    /// A hold on `storage`.
    init(storage: TrackedStreamStorage<Element>) {
        self.storage = storage
    }

    /// The last consumer copy is gone.
    deinit {
        storage.terminate()
    }
}

/// The buffer, the waiting consumers and the termination of one `TrackedStream`.
final class TrackedStreamStorage<Element: Sendable>: Sendable {
    /// Everything, under one lock.
    private let state: Mutex<StreamState<Element>>

    /// Empty storage buffering under `policy`.
    init(policy: TrackedStreamBuffering) {
        state = Mutex(StreamState(policy: policy))
    }

    /// The next element, or a tracked wait for one.
    func next() async -> Element? {
        let token = ParkToken.current
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Element?, Never>) in
                let taken = state.withLock { state -> TakeOutcome<Element> in
                    if let element = state.popFirst() {
                        return .element(element)
                    }
                    guard case .open = state.phase else {
                        return .ended(StreamTermination(waiters: [], handler: nil))
                    }
                    guard !Task.isCancelled else {
                        return .ended(state.terminateTaking())
                    }
                    state.waiters.append(StreamWaiter(ticket: ticket, continuation: continuation, token: token))
                    token?.park()
                    return .parked
                }
                switch taken {
                case .element(let element):
                    continuation.resume(returning: element)
                case .ended(let termination):
                    continuation.resume(returning: nil)
                    termination.run()
                case .parked:
                    break
                }
            }
        } onCancel: {
            let termination = state.withLock { state -> StreamTermination<Element> in
                guard state.waiters.contains(where: { $0.ticket == ticket }) else {
                    return StreamTermination(waiters: [], handler: nil)
                }
                return state.terminateTaking()
            }
            termination.run()
        }
    }

    /// Hands `element` to the longest-waiting consumer or buffers it.
    func yield(_ element: Element) -> TrackedStreamYield<Element> {
        let outcome = state.withLock { state -> YieldOutcome<Element> in
            guard case .open = state.phase else {
                return .done(.terminated)
            }
            guard state.waiters.isEmpty else {
                let waiter = state.waiters.removeFirst()
                waiter.token?.unpark()
                return .deliver(waiter.continuation)
            }
            return .done(state.buffer(element))
        }
        switch outcome {
        case .deliver(let continuation):
            continuation.resume(returning: element)
            return .enqueued
        case .done(let result):
            return result
        }
    }

    /// Ends the stream after its buffer; wakes every waiting consumer with `nil` (there is nothing buffered when one
    /// waits).
    func finish() {
        let ended = state.withLock { state -> FinishOutcome<Element> in
            guard case .open = state.phase else {
                return FinishOutcome(waiters: [], handler: nil)
            }
            state.phase = .finished
            let waiters = state.waiters
            state.waiters = []
            waiters.forEach { $0.token?.unpark() }
            let handler = state.handler
            state.handler = nil
            return FinishOutcome(waiters: waiters.map(\.continuation), handler: handler)
        }
        ended.waiters.forEach { $0.resume(returning: nil) }
        ended.handler?(.finished)
    }

    /// The consumer released the stream: drops the buffer and reports `.cancelled` unless it had finished.
    func terminate() {
        state.withLock { $0.terminateTaking() }.run()
    }

    /// The handler waiting to run.
    var terminationHandler: (@Sendable (TrackedStreamTermination) -> Void)? {
        state.withLock { $0.handler }
    }

    /// Stores `handler`, or runs it at once when the stream has already ended.
    func setTerminationHandler(_ handler: (@Sendable (TrackedStreamTermination) -> Void)?) {
        let ended = state.withLock { state -> TrackedStreamTermination? in
            switch state.phase {
            case .open:
                state.handler = handler
                return nil
            case .finished:
                return .finished
            case .terminated:
                return .cancelled
            }
        }
        if let ended {
            handler?(ended)
        }
    }
}

/// One stream's mutable state.
private struct StreamState<Element: Sendable> {
    /// How many unread elements are kept.
    let policy: TrackedStreamBuffering
    /// Unread elements from `head` on.
    var elements: [Element] = []
    /// The index of the oldest unread element.
    var head = 0
    /// Consumers parked for an element, longest-waiting first.
    var waiters: [StreamWaiter<Element>] = []
    /// The last waiter ticket handed out.
    var nextTicket = 0
    /// Whether the stream still takes elements.
    var phase = StreamPhase.open
    /// Runs once at the end.
    var handler: (@Sendable (TrackedStreamTermination) -> Void)?

    /// A state buffering under `policy`.
    init(policy: TrackedStreamBuffering) {
        self.policy = policy
    }

    /// Unread elements.
    var count: Int {
        elements.count - head
    }

    /// Takes the oldest unread element.
    mutating func popFirst() -> Element? {
        guard head < elements.count else {
            return nil
        }
        let element = elements[head]
        head += 1
        if head == elements.count {
            elements.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 32, head * 2 >= elements.count {
            elements.removeFirst(head)
            head = 0
        }
        return element
    }

    /// Buffers `element` under the policy.
    mutating func buffer(_ element: Element) -> TrackedStreamYield<Element> {
        switch policy {
        case .unbounded:
            elements.append(element)
            return .enqueued
        case .bufferingOldest(let limit):
            guard count < limit else {
                return .dropped(element)
            }
            elements.append(element)
            return .enqueued
        case .bufferingNewest(let limit):
            guard limit > 0 else {
                return .dropped(element)
            }
            guard count >= limit, let oldest = popFirst() else {
                elements.append(element)
                return .enqueued
            }
            elements.append(element)
            return .dropped(oldest)
        }
    }

    /// Terminates the stream: drops the buffer, takes every parked consumer (counted busy again, in this critical
    /// section) to resume with `nil`, and takes the handler to run with `.cancelled` unless the stream had already
    /// finished or been terminated.
    mutating func terminateTaking() -> StreamTermination<Element> {
        elements = []
        head = 0
        let woken = waiters
        waiters = []
        woken.forEach { $0.token?.unpark() }
        guard case .open = phase else {
            phase = .terminated
            return StreamTermination(waiters: woken.map(\.continuation), handler: nil)
        }
        phase = .terminated
        let taken = handler
        handler = nil
        return StreamTermination(waiters: woken.map(\.continuation), handler: taken)
    }
}

/// A consumer parked for an element.
private struct StreamWaiter<Element: Sendable> {
    /// Identifies the wait for its cancellation.
    let ticket: Int
    /// Resumed with the element, or `nil` at the end.
    let continuation: CheckedContinuation<Element?, Never>
    /// The consumer's tracked slot.
    let token: ParkToken?
}

/// Whether a stream takes elements.
private enum StreamPhase {
    /// Taking elements.
    case open
    /// Finished by the producer; the buffer is still read.
    case finished
    /// Ended by the consumer; the buffer was dropped.
    case terminated
}

/// What a consumer's `next()` found.
private enum TakeOutcome<Element: Sendable> {
    /// A buffered element.
    case element(Element)
    /// The end, with what this call's termination of the stream left to do (nothing when it had ended already).
    case ended(StreamTermination<Element>)
    /// The consumer parked.
    case parked
}

/// What a `yield` does once the lock is released.
private enum YieldOutcome<Element: Sendable> {
    /// Resume this consumer with the element.
    case deliver(CheckedContinuation<Element?, Never>)
    /// Nothing to resume; the result.
    case done(TrackedStreamYield<Element>)
}

/// What a `finish()` does once the lock is released.
private struct FinishOutcome<Element: Sendable> {
    /// Consumers to resume with `nil`.
    let waiters: [CheckedContinuation<Element?, Never>]
    /// The handler to run with `.finished`.
    let handler: (@Sendable (TrackedStreamTermination) -> Void)?
}

/// What a consumer's termination of the stream (its cancellation, the release of the stream) does once the lock is
/// released: every parked consumer, the cancelled one included, ends its loop, and the handler runs once.
private struct StreamTermination<Element: Sendable> {
    /// The parked consumers, already counted busy, to resume with `nil`.
    let waiters: [CheckedContinuation<Element?, Never>]
    /// The handler to run with `.cancelled`, `nil` when the stream had already ended.
    let handler: (@Sendable (TrackedStreamTermination) -> Void)?

    /// Resumes the consumers and runs the handler.
    func run() {
        waiters.forEach { $0.resume(returning: nil) }
        handler?(.cancelled)
    }
}
