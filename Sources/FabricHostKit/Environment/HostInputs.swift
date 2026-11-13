internal import FabricAccount
internal import FabricCore
internal import FabricNet
internal import FabricRuntime
internal import FabricStore
internal import Synchronization

/// The operating-system events of the host, driven by control lines (PN 4.3: sleep and wake, session lock, display
/// sleep and path changes reach the runtime through the same `SystemEvents` stream `WorkspaceSystemEvents` feeds in
/// the roles, so the same code paths run).
///
/// ```swift
/// events.deliver(.willSleep)
/// ```
final class HostSystemEvents: SystemEvents {
    /// The runtime's subscription.
    private let broadcast = TrackedFanOut<SystemEvent>(buffering: .bufferingNewest(64))

    /// A source with no events yet.
    init() {}

    /// Events delivered after the call.
    func events() -> TrackedStream<SystemEvent> {
        broadcast.subscribe()
    }

    /// Delivers `event` to every subscriber.
    func deliver(_ event: SystemEvent) {
        broadcast.publish(event)
    }

    /// Ends every subscription (the host quits).
    func finish() {
        broadcast.finish()
    }
}

/// The system-wide input idle time of the host (`InputIdleSource`, PN 1.3.6), set by the `idle` control line: a fixed
/// number of seconds, or a time that grows with the host's suspending clock from the moment it was set (PN-S44: the
/// user stops typing and the clock runs on).
///
/// Until the first `idle` line the user typed a second ago, so an app host publishing facts is attended.
final class HostInputIdle: InputIdleSource {
    /// The host's suspending clock, which a growing idle time follows.
    private let clock: OpenedClock
    /// The current setting.
    private let setting: Mutex<IdleSetting>

    /// An idle source on `clock`, one second idle.
    init(clock: OpenedClock) {
        self.clock = clock
        setting = Mutex(.fixed(.seconds(1)))
    }

    /// Fixes the idle time at `idle`.
    func fix(_ idle: Duration) {
        setting.withLock { $0 = .fixed(idle) }
    }

    /// Starts the idle time at `idle` now and lets it grow with the clock.
    func grow(from idle: Duration) {
        let now = clock.now
        setting.withLock { $0 = .growing(from: idle, since: now) }
    }

    /// Time since the last input.
    func idleNow() -> Duration {
        switch setting.withLock({ $0 }) {
        case .fixed(let idle): idle
        case .growing(let idle, let since): idle + since.duration(to: clock.now)
        }
    }
}

/// How the host's idle time is set.
private enum IdleSetting: Sendable {
    /// A fixed idle time.
    case fixed(Duration)
    /// An idle time that started at a value and grows with the clock.
    case growing(from: Duration, since: ClockReading)
}

/// Where each account's requests go (`AccountEndpoints`): the homeserver of its registry row, or one URL for every
/// account when the host was started with `--homeserver` (a fault proxy in front of the server), or the URL
/// `--homeserver-of` names for the server of its user ID (a fault proxy in front of each server).
struct HostEndpoints: AccountEndpoints {
    /// The registry.
    let registry: AccountRegistry
    /// The choice of the command line.
    let choice: HomeserverChoice

    /// The homeserver of `account`: `notRegistered` only when the registry holds no row for it, `unreadable` while the
    /// registry cannot be read (a `byServer` choice falls back to its default server either way).
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        if case .fixed(let url) = choice {
            return .found(url)
        }
        let row: RegisteredAccount?
        do {
            row = try await registry.accounts().first(where: { $0.key == account })
        } catch {
            if case .byServer(let fallback, _) = choice {
                return .found(fallback)
            }
            return .unreadable
        }
        if case .byServer(let fallback, let servers) = choice {
            return .found(row.flatMap { servers[$0.userId.server.rawValue] } ?? fallback)
        }
        guard let row else {
            return .notRegistered
        }
        return .found(row.homeserver)
    }
}

/// This Mac's identity with an optional boot session of the test's choosing (`--boot-session`), so a reboot can be
/// simulated without one (EI 1.7: only a boot-session change runs the identity gate).
struct HostMachine: HostIdentitySource {
    /// The system's answers.
    let system: HostIdentity
    /// The boot session choice.
    let boot: BootSessionChoice

    /// This Mac's hardware UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try system.hostUUID()
    }

    /// The chosen boot session, or the system's.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        switch boot {
        case .system: try system.bootSession()
        case .fixed(let bytes): try BootSessionUUID(bytes: bytes)
        }
    }
}
