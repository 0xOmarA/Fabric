package import FabricCore
internal import Synchronization

/// What the stand-in person in front of a test copy does (`FABRIC_SUITE_ATTENTION`): a test copy is never made the
/// active application, because that would take the keyboard from the person working at the Mac, so without a stand-in
/// it never counts as looked at and never sends a read receipt.
package enum SuiteAttendance: String, Sendable, Equatable, CaseIterable {
    /// Someone is looking at the main window: the app is active, the window key and visible, the session active and
    /// the last input happening now.
    case attended
    /// Nobody is: the window is not attended and the last input is a day ago.
    case idle

    /// The environment variable a test copy reads its first value from.
    package static let variable = "FABRIC_SUITE_ATTENTION"
}

/// Where the app's attention facts come from (ES 1.8.12, PN 1.11.3): what AppKit, the login session and the system's
/// input idle time report, or a test copy's stand-in. Every consumer of the facts reads them through this one value
/// (the window's attention publisher for the window, session and input facts; the composition for the input idle source
/// of the runtime, the receipt gate and presence), so everything downstream runs its real code on the stand-in's
/// facts. Only a test copy on a data root of its own makes a stand-in (`SuiteAttentionChoice`); every other process
/// reads `.observed`, which hands each observed fact back unchanged.
///
/// ```swift
/// let reading = AttentionReading.standIn(SuiteAttention(.attended))
/// reading.window(observed: .notAttended)       // .keyAndVisible
/// reading.inputIdle(observed: SystemInputIdle()).idleNow()   // .zero
/// ```
package enum AttentionReading: Sendable {
    /// The facts as observed.
    case observed
    /// The facts of a test copy's stand-in.
    case standIn(SuiteAttention)

    /// The main window's attention: as observed, or the stand-in's.
    package func window(observed: WindowAttention) -> WindowAttention {
        switch self {
        case .observed: observed
        case .standIn(let standIn):
            switch standIn.attendance {
            case .attended: .keyAndVisible
            case .idle: .notAttended
            }
        }
    }

    /// The login session's attention: as observed, active while the stand-in attends.
    package func session(observed: SessionAttention) -> SessionAttention {
        switch self {
        case .observed: observed
        case .standIn(let standIn):
            switch standIn.attendance {
            case .attended: .active
            case .idle: observed
            }
        }
    }

    /// The last input in Fabric's windows: as observed, none while the stand-in is idle (so input that reaches a test
    /// copy's window, such as the pointer of the person at the Mac passing over it, never counts).
    package func lastInput(observed: InputHistory) -> InputHistory {
        switch self {
        case .observed: observed
        case .standIn(let standIn):
            switch standIn.attendance {
            case .attended: observed
            case .idle: .none
            }
        }
    }

    /// Whether a surface the app shows over its window while someone types (the composer's suggestion list) hides while
    /// the app is not the active one, as AppKit hides it in every running app; not while a test copy's stand-in attends,
    /// which reads the app as active although a test copy is never made active.
    package var hidesSurfacesWhileInactive: Bool {
        switch self {
        case .observed: true
        case .standIn(let standIn): standIn.attendance != .attended
        }
    }

    /// The system-wide input idle source the runtime, the receipt gate and presence read: `observed`, or the stand-in.
    package func inputIdle(observed: any InputIdleSource) -> any InputIdleSource {
        switch self {
        case .observed: observed
        case .standIn(let standIn): standIn
        }
    }
}

/// A test copy's stand-in person (`AttentionReading.standIn`): one value, `attended` or `idle`, that a test switches
/// while the app runs through the acceptance driver's socket (`SuiteDriverCommands`' `attention` command), with no
/// keystroke and no activation. Each switch tells the observers on the main thread at once, so the window publishes the
/// new facts at its next frame; the input idle time is read from it at every evaluation.
///
/// ```swift
/// let standIn = SuiteAttention(.attended)
/// standIn.observe { attendance in publisher.attentionReadingChanged() }
/// standIn.set(.idle)
/// ```
package final class SuiteAttention: InputIdleSource, Sendable {
    /// The value and the observers.
    private let state: Mutex<StandInState>

    /// A stand-in starting at `attendance`.
    package init(_ attendance: SuiteAttendance) {
        state = Mutex(StandInState(attendance: attendance, observers: []))
    }

    /// What the stand-in does now.
    package var attendance: SuiteAttendance {
        state.withLock { $0.attendance }
    }

    /// Switches to `attendance` and tells every observer, in the order they began observing; the same value again
    /// tells nobody.
    @MainActor
    package func set(_ attendance: SuiteAttendance) {
        let observers = state.withLock { state -> [@MainActor @Sendable (SuiteAttendance) -> Void] in
            guard state.attendance != attendance else {
                return []
            }
            state.attendance = attendance
            return state.observers
        }
        for observer in observers {
            observer(attendance)
        }
    }

    /// Calls `observer` with each later switch, for the stand-in's lifetime.
    package func observe(_ observer: @escaping @MainActor @Sendable (SuiteAttendance) -> Void) {
        state.withLock { $0.observers.append(observer) }
    }

    /// No idle time while attended (input is happening now); the longest reading, a day, while idle.
    package func idleNow() -> Duration {
        switch attendance {
        case .attended: .zero
        case .idle: IdleReading.ceiling
        }
    }
}

/// A stand-in's value and observers, under one lock.
private struct StandInState {
    /// The value.
    var attendance: SuiteAttendance
    /// Told of each switch.
    var observers: [@MainActor @Sendable (SuiteAttendance) -> Void]
}
