package import FabricCore
package import FabricStore

/// The process signals as every component of one process sees them (backbone 2.5): each post goes to the platform
/// (other processes, over `DistributedNotificationCenter`) and to this process's own subscribers, and the platform's
/// incoming signals reach the same subscribers once the process runtime forwards them (`forwardPlatform()`, a child
/// of the runtime). So a component that waits for `accountsChanged` sees the registry transitions of its own process
/// as well as the other's, and any number of components may subscribe.
///
/// The composition root wraps the platform's signals once and builds the registry and the environment with the
/// wrapper.
///
/// ```swift
/// let signals = LoopbackSignals(platform: DistributedProcessSignals())
/// let registry = try await AccountRegistry.open(paths, writer: .app, profile: .app, signals: signals)
/// group.addTask { await signals.forwardPlatform() }
/// ```
package final class LoopbackSignals: ProcessSignals {
    /// The platform's signals.
    private let platform: any ProcessSignals
    /// This process's subscribers.
    private let local = TrackedFanOut<ProcessSignal>(buffering: .bufferingNewest(64))

    /// A loopback over `platform`.
    package init(platform: any ProcessSignals) {
        self.platform = platform
    }

    /// Posts to the other processes and to this process's subscribers.
    package func post(_ signal: ProcessSignal) {
        platform.post(signal)
        local.publish(signal)
    }

    /// Every later signal, posted here or by another process.
    package func incoming() -> TrackedStream<ProcessSignal> {
        local.subscribe()
    }

    /// Forwards the platform's incoming signals to this process's subscribers until the calling task is cancelled.
    package func forwardPlatform() async {
        for await signal in platform.incoming() {
            local.publish(signal)
        }
    }
}

/// Signals that reach no other process (a test host's single process, and tests).
package struct LocalOnlySignals: ProcessSignals {
    /// The signals.
    package init() {}

    /// Drops the post (the loopback delivers it locally).
    package func post(_ signal: ProcessSignal) {}

    /// No signals from other processes.
    package func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
