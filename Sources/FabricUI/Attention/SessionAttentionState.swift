package import FabricCore
package import FabricRuntime

/// The `session` part of the attention facts (ES 1.8.12, PN 1.3.6): active while the login session is in front and
/// unlocked and at least one display is awake; inactive after a lock or user switch, and while every display sleeps
/// (`displaysAsleep` until `displaysAwake`).
///
/// A process starts with its session in front and its displays awake, which is how it finds them at launch.
///
/// ```swift
/// var state = SessionAttentionState()
/// state.apply(.displaysAsleep)     // state.attention == .inactive
/// state.apply(.displaysAwake)      // state.attention == .active
/// ```
nonisolated package struct SessionAttentionState: Sendable, Equatable {
    /// Whether the session is in front and unlocked.
    private var presence = SessionFront.present
    /// Whether some display is awake.
    private var displays = DisplayWakefulness.awake

    /// A session in front with its displays awake.
    package init() {}

    /// The facts' session state.
    package var attention: SessionAttention {
        switch (presence, displays) {
        case (.present, .awake): .active
        case (.absent, _), (_, .asleep): .inactive
        }
    }

    /// Applies one system event; sleep, wake and path changes leave the session as it is.
    package mutating func apply(_ event: SystemEvent) {
        switch event {
        case .sessionInactive: presence = .absent
        case .sessionActive: presence = .present
        case .displaysAsleep: displays = .asleep
        case .displaysAwake: displays = .awake
        case .willSleep, .didWake, .path: return
        }
    }
}

/// Whether the login session is in front and unlocked.
nonisolated private enum SessionFront: Sendable, Equatable {
    /// In front and unlocked.
    case present
    /// Locked or switched away.
    case absent
}

/// Whether at least one display is awake.
nonisolated private enum DisplayWakefulness: Sendable, Equatable {
    /// Some display is awake.
    case awake
    /// Every display sleeps.
    case asleep
}
