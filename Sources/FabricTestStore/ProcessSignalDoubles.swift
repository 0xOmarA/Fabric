package import FabricCore
package import FabricStore
import Synchronization

/// A single process. The runtime handles local delivery and there are no external wakeups.
package struct LocalOnlySignals: ProcessSignals {
    /// Needs no shared state.
    package init() {}

    /// No other process to notify.
    package func post(_ signal: ProcessSignal) {}

    /// No listener to wait for.
    package func incoming() -> TrackedStream<ProcessSignal> { .ended() }
}

/// Record outgoing wakeups in order without sending them back to the caller.
package final class RecordedSignals: ProcessSignals {
    /// All posts so far.
    private let posts = Mutex<[ProcessSignal]>([])

    /// Starts empty.
    package init() {}

    /// An ordered snapshot, including duplicates.
    package var posted: [ProcessSignal] { posts.withLock { $0 } }

    /// Record one post.
    package func post(_ signal: ProcessSignal) {
        posts.withLock { $0.append(signal) }
    }

    /// No other process is running.
    package func incoming() -> TrackedStream<ProcessSignal> { .ended() }
}

/// Deliver each post to every current subscriber, including the posting process.
package final class BroadcastSignals: ProcessSignals {
    /// The active subscriptions.
    private let subscribers = TrackedFanOut<ProcessSignal>(buffering: .unbounded)

    /// Starts without subscribers.
    package init() {}

    /// Deliver to every subscriber.
    package func post(_ signal: ProcessSignal) { subscribers.publish(signal) }

    /// Subscribe to future posts.
    package func incoming() -> TrackedStream<ProcessSignal> { subscribers.subscribe() }
}
