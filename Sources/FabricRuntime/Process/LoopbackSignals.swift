package import FabricCore
package import FabricStore

/// The process signals as every component of one process sees them (backbone 2.5): each post goes to the platform
/// (other processes, over `DistributedNotificationCenter`) and to this process's own subscribers, and the platform's
/// incoming signals reach the same subscribers once the process runtime forwards them (`forwardPlatform(_:)`, a child
/// of the runtime, over the subscription `platformIncoming()` made when the runtime started). So a component that
/// waits for `accountsChanged` sees the registry transitions of its own process as well as the other's, and any number
/// of components may subscribe.
///
/// A subscription receives only the signals posted after it is made, so a component subscribes before it reads what
/// they announce changes of; the runtime makes both of its subscriptions before it reads the registry.
///
/// The composition root wraps the platform's signals once and builds the registry and the environment with the
/// wrapper.
///
/// ```swift
/// let signals = LoopbackSignals(platform: DistributedProcessSignals())
/// let registry = try await AccountRegistry.open(paths, writer: .app, profile: .app, signals: signals)
/// let platform = signals.platformIncoming()
/// group.addTask { await signals.forwardPlatform(platform) }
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

    /// The signals other processes post from now on, as the platform delivers them, for `forwardPlatform(_:)`.
    package func platformIncoming() -> TrackedStream<ProcessSignal> {
        platform.incoming()
    }

    /// Forwards `incoming`, a subscription of `platformIncoming()`, to this process's subscribers until it ends or the
    /// calling task is cancelled.
    package func forwardPlatform(_ incoming: TrackedStream<ProcessSignal>) async {
        for await signal in incoming {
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
