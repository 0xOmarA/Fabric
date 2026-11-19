package import FabricCore
package import FabricStore

/// The conditions outside the store that decide when remote steps may run (backbone 4.4, 4.6): the network
/// path, the credential generation and system wakes. FabricRuntime implements it over `NWPathMonitor`, the
/// credential store and the OS sleep and wake events; tests drive it directly.
///
/// The engine reads `current()` when it needs a value now and consumes `events()` for changes; a lost event
/// costs latency only, because every wait is re-evaluated against `current()`. The engine's wait for the next event
/// is a tracked wait (`TrackedStream`, backbone 3.7), so implementations hand out their streams through
/// `TrackedFanOut`.
package protocol WorkConditions: Sendable {
    /// The conditions now.
    func current() -> WorkConditionSnapshot
    /// Changes as they happen, for as long as the engine listens.
    func events() -> TrackedStream<WorkConditionEvent>
}

/// The conditions at one moment.
package struct WorkConditionSnapshot: Sendable, Hashable {
    /// The network path.
    package let path: PathStatus
    /// The credential generation.
    package let credentials: CredentialEpoch

    /// A snapshot from its parts.
    package init(path: PathStatus, credentials: CredentialEpoch) {
        self.path = path
        self.credentials = credentials
    }
}

/// One change of the conditions.
package enum WorkConditionEvent: Sendable, Hashable {
    /// The network path changed.
    case path(PathStatus)
    /// The owner refreshed the credentials (a new generation).
    case credentials(CredentialEpoch)
    /// The system woke from sleep.
    case wake
    /// The path stayed satisfied but now routes through another primary interface: a VPN connected or disconnected, or
    /// the Mac moved from Wi-Fi to Ethernet. A server that was out of reach may be reachable now.
    case networkChanged
    /// The person asked for this intent now (Create Identity pressed while the identity's setup waits out a backoff
    /// after server errors): it is tried again at once, its attempts counted from the first again.
    case retryNow(IntentID)
}

/// Whether a network path is available (`NWPathMonitor`'s status, backbone 4.6 `connectivity`).
package enum PathStatus: Sendable, Hashable {
    /// Requests can leave.
    case satisfied
    /// No path; remote steps wait without counting attempts.
    case unsatisfied
}

/// The credential generation as the engine compares it: a step that failed with `credentialsRejected` under one
/// epoch resumes once the epoch changes (backbone 4.6 `waitForCredentials`).
package struct CredentialEpoch: Sendable, Hashable {
    /// The generation number.
    package let value: Int64

    /// An epoch.
    package init(_ value: Int64) {
        self.value = value
    }
}
