package import FabricRuntime

/// Whether this login session is the one in front and unlocked (PN 1.3.6), from two independent sources: the
/// workspace's session notifications (fast user switching) and the screen-lock distributed notes.
///
/// The runtime needs one answer, so `SystemEvent.sessionInactive` is reported when the session stops being both
/// active and unlocked, and `sessionActive` only once both hold again ("back to this session, unlocked"); a lock
/// while switched away, or an unlock before the switch back, changes nothing visible.
///
/// ```swift
/// var presence = SessionPresence()
/// presence.apply(.screenLocked)        // .some(.sessionInactive)
/// presence.apply(.switchedAway)        // nil: already inactive
/// presence.apply(.screenUnlocked)      // nil: still switched away
/// presence.apply(.switchedBack)        // .some(.sessionActive)
/// ```
package struct SessionPresence: Sendable, Equatable {
    /// Whether the session is the one in front.
    private var switching: SessionSwitch = .inFront
    /// Whether the screen is locked.
    private var lock: ScreenLock = .unlocked

    /// A session in front and unlocked, which is how a process finds its session when it starts.
    package init() {}

    /// Applies one change and returns the event to report, if the combined answer changed.
    package mutating func apply(_ change: SessionChange) -> SystemEvent? {
        let before = isPresent
        switch change {
        case .switchedAway: switching = .away
        case .switchedBack: switching = .inFront
        case .screenLocked: lock = .locked
        case .screenUnlocked: lock = .unlocked
        }
        switch (before, isPresent) {
        case (.present, .absent): return .sessionInactive
        case (.absent, .present): return .sessionActive
        case (.present, .present), (.absent, .absent): return nil
        }
    }

    /// The combined answer.
    private var isPresent: Presence {
        switch (switching, lock) {
        case (.inFront, .unlocked): .present
        case (.away, _), (_, .locked): .absent
        }
    }
}

/// One change of the session's state.
package enum SessionChange: Sendable, Equatable {
    /// `NSWorkspace.sessionDidResignActiveNotification`: another user's session is in front.
    case switchedAway
    /// `NSWorkspace.sessionDidBecomeActiveNotification`.
    case switchedBack
    /// The `com.apple.screenIsLocked` distributed note.
    case screenLocked
    /// The `com.apple.screenIsUnlocked` distributed note.
    case screenUnlocked
}

/// Whether the session is in front.
enum SessionSwitch: Sendable, Equatable {
    /// It is the active console session.
    case inFront
    /// Another session is.
    case away
}

/// Whether the screen is locked.
enum ScreenLock: Sendable, Equatable {
    /// Locked.
    case locked
    /// Unlocked.
    case unlocked
}

/// The combined answer of `SessionPresence`.
enum Presence: Sendable, Equatable {
    /// In front and unlocked.
    case present
    /// Switched away or locked.
    case absent
}
