internal import Foundation

/// The system activity that keeps the Mac awake during a call (ES 1.6.6, V10): `ProcessInfo.beginActivity`
/// with `.userInitiated` and `.idleSystemSleepDisabled`, plus `.idleDisplaySleepDisabled` when the call has
/// video, from ICE `connected` until the session ends. A safe API, no IOKit.
///
/// The token is a non-`Sendable` object, so the activity lives in the engine's main-actor domain with the session
/// that began it; `end()` is idempotent, and the session calls it on every release path. While the activity is
/// held, `pmset -g assertions` lists it under the process with the configured reason, which is how the call tests
/// check that an ended call holds nothing.
///
/// ```swift
/// var power = PowerActivity.idle
/// power.begin(reason: "Fabric call", display: .keepAwake)
/// power.end()
/// ```
@MainActor
struct PowerActivity {
    /// The held activity, if any.
    private var state: PowerState

    /// No activity held.
    static var idle: PowerActivity { PowerActivity(state: .idle) }

    /// Whether an activity is held.
    var isHeld: Bool {
        switch state {
        case .idle: false
        case .held: true
        }
    }

    /// Begins the activity unless one is already held.
    mutating func begin(reason: String, display: DisplaySleep) {
        guard case .idle = state else {
            return
        }
        var options: ProcessInfo.ActivityOptions = [.userInitiated, .idleSystemSleepDisabled]
        switch display {
        case .keepAwake: options.insert(.idleDisplaySleepDisabled)
        case .mayDim: break
        }
        state = .held(ProcessInfo.processInfo.beginActivity(options: options, reason: reason))
    }

    /// Ends the activity if one is held.
    mutating func end() {
        guard case .held(let token) = state else {
            return
        }
        ProcessInfo.processInfo.endActivity(token)
        state = .idle
    }
}

/// Whether a call keeps the display awake as well as the system.
enum DisplaySleep: Sendable, Equatable {
    /// Video is shown or sent: the display stays on.
    case keepAwake
    /// A voice call: the display may sleep, the system may not.
    case mayDim
}

/// The activity token, when held.
private enum PowerState {
    /// Nothing held.
    case idle
    /// The token `beginActivity` returned.
    case held(any NSObjectProtocol)
}
