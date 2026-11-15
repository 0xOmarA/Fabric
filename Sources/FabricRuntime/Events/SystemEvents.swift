package import FabricCore
package import FabricNet
internal import FabricStore
package import FabricSync

/// Operating-system events the runtime reacts to (PN 1.3.6): declared here, implemented by FabricPlatform's
/// `WorkspaceSystemEvents` over `NSWorkspace` notifications and one `NWPathMonitor`, and by a test double in
/// `FabricHost`.
///
/// ```swift
/// for await event in systemEvents.events() {
///     runtime.systemEvent(event)
/// }
/// ```
package protocol SystemEvents: Sendable {
    /// Sleep, wake, session and path changes in arrival order; the stream ends when the source stops.
    func events() -> TrackedStream<SystemEvent>
}

/// One operating-system event (PN 1.3.6).
package enum SystemEvent: Sendable, Equatable {
    /// `NSWorkspace.willSleepNotification`.
    case willSleep
    /// `NSWorkspace.didWakeNotification`.
    case didWake
    /// Fast user switch away or screen lock (`sessionDidResignActive`, the screen-lock distributed note).
    case sessionInactive
    /// Back to this session, unlocked.
    case sessionActive
    /// `NSWorkspace.screensDidSleepNotification`: every display is asleep.
    case displaysAsleep
    /// `NSWorkspace.screensDidWakeNotification`.
    case displaysAwake
    /// The single `NWPathMonitor` reported a new status.
    case path(PathStatus)
}

/// Network path status as the runtime needs it (PN 1.3.6). Change record CR-W3-3: a satisfied path carries its
/// primary interface (`NWPath.availableInterfaces.first`), because the request coordinator starts a network epoch
/// when the primary interface changes (ES 1.3.7).
package enum PathStatus: Sendable, Equatable {
    /// `NWPath.Status.satisfied`, routed through this interface.
    case satisfied(PrimaryInterface)
    /// `.unsatisfied` or `.requiresConnection`.
    case unsatisfied
}

extension SystemEvent {
    /// The coordinator's network observation for this event (ES 1.3.7): wakes and path changes only; session and
    /// display changes concern attention, never the network.
    package var networkObservation: NetworkObservation? {
        switch self {
        case .didWake: .wake
        case .path(.satisfied(let interface)): .pathSatisfied(interface)
        case .path(.unsatisfied): .pathUnsatisfied
        case .willSleep, .sessionInactive, .sessionActive, .displaysAsleep, .displaysAwake: nil
        }
    }
}

extension SystemEvent {
    /// The change of the session this event makes to whether the person is at the Mac (`PresenceAttendance`): a lock or
    /// a switch of session, sleep, and their ends. Displays that sleep say nothing of their own: the screen locks or the
    /// input stops too.
    package var attendanceChange: AttendanceSessionChange? {
        switch self {
        case .sessionInactive: .sessionInactive
        case .sessionActive: .sessionActive
        case .willSleep: .willSleep
        case .didWake: .didWake
        case .displaysAsleep, .displaysAwake, .path: nil
        }
    }
}

/// A source with no events (a host role without a system to observe, and tests that drive none).
package struct NoSystemEvents: SystemEvents {
    /// The source.
    package init() {}

    /// A stream that finishes at once.
    package func events() -> TrackedStream<SystemEvent> {
        TrackedStream.ended()
    }
}
