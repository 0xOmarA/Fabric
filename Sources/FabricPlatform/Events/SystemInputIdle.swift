package import FabricCore
internal import CoreGraphics

/// System-wide time since the last user input in this login session (PN 1.3.6, PN-B20): the `InputIdleSource` of
/// both roles, over `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType:)` for any input
/// event type, which needs no permission and no event monitoring.
///
/// The attention consumers (the writer at `BEGIN`, the receipt gate driver at each evaluation, the headless role's
/// presence check before a permission request) read it when they evaluate, so input anywhere in the session counts,
/// not only input in Fabric's windows (attack R1-B2).
///
/// ```swift
/// let idle = SystemInputIdle()
/// let facts = published.refreshingLastInput(idle: idle.idleNow(), at: .now)
/// ```
package struct SystemInputIdle: InputIdleSource {
    /// The source.
    package init() {}

    /// Time since the last keyboard, pointer or trackpad input anywhere in the session, read now. The any-input event
    /// type (`kCGAnyInputEventType`, all bits set) always converts, since an imported C enum accepts every raw value;
    /// were it ever refused, the reading would be "input now", which only delays a conclusion of idleness.
    package func idleNow() -> Duration {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else {
            return .zero
        }
        return IdleReading.duration(seconds: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput))
    }
}

/// The conversion of the system's idle reading in seconds into a `Duration`.
package enum IdleReading {
    /// The longest idle time reported: a day. A longer reading is as idle as a day for every consumer (whose bounds
    /// are minutes), and the bound keeps the conversion far from `Duration`'s range.
    package static let ceiling: Duration = .seconds(86_400)

    /// `seconds` as a duration: a negative or not-a-number reading is no idle time (the input is happening now), a
    /// reading above the ceiling or infinite is the ceiling.
    package static func duration(seconds: Double) -> Duration {
        guard !seconds.isNaN, seconds > 0 else {
            return .zero
        }
        let ceilingSeconds = Double(ceiling.components.seconds)
        guard seconds < ceilingSeconds else {
            return ceiling
        }
        return .milliseconds(Int64(seconds * 1_000))
    }
}
