package import Foundation

/// Whether a test copy also takes stand-ins for the Mac's sleep, wake and network path from the acceptance runner
/// (`FABRIC_SUITE_SYSTEM_EVENTS=<prefix>`): rows E14 and G8 may not put this Mac to sleep or take its network away, so
/// the runner posts distributed notes under the run's own prefix (`axdrive system-note`), and the copy's
/// `WorkspaceSystemEvents` turns each into the event the system's own notification or path monitor would give.
///
/// | Note | Event |
/// |---|---|
/// | `<prefix>.willSleep` | `willSleep`, as `NSWorkspace.willSleepNotification` |
/// | `<prefix>.didWake` | `didWake`, as `NSWorkspace.didWakeNotification` |
/// | `<prefix>.pathLost` | the path unsatisfied, as the path monitor reports a network that went |
/// | `<prefix>.pathRestored` | the path satisfied again through the primary interface the monitor last reported, as it reports the network back; nothing while the path is not lost |
///
/// Only a suite bundle reads the setting (`AppLaunchOptions.read`, `AgentLaunchOptions.read`), and only a prefix of the
/// test identities' namespace, `app.fabric.test.` followed by letters, digits, dots and dashes; every production
/// process observes the system's notifications and its path monitor alone. The stand-ins come in beside the real
/// sources, never instead: a real wake still reaches a test copy. What they do not stand for, and stays a step by hand:
/// the process suspended through a real sleep (its timers and connections frozen and the time jump on wake), sockets
/// failing when an interface goes down, and new addresses after a network comes back.
package enum SuiteSystemEvents: Sendable, Equatable {
    /// The system's sources alone: every production process.
    case none
    /// The system's sources and the runner's notes under `prefix`.
    case notes(prefix: String)

    /// The environment variable that names the prefix.
    package static let variable = "FABRIC_SUITE_SYSTEM_EVENTS"
    /// The namespace every prefix must be in.
    package static let namespace = "app.fabric.test."

    /// The choice `value` names: the notes under it when it is a prefix of the test namespace made of letters, digits,
    /// dots and dashes; none for anything else or nothing.
    package init(_ value: String?) {
        guard let value, value.hasPrefix(Self.namespace), value.count > Self.namespace.count, !value.hasSuffix("."),
            value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else {
            self = .none
            return
        }
        self = .notes(prefix: value)
    }

    /// The note of `kind` under the prefix; none without one.
    package func name(_ kind: Note) -> Notification.Name? {
        switch self {
        case .none: nil
        case .notes(let prefix): Notification.Name(prefix + "." + kind.rawValue)
        }
    }

    /// The notes the runner posts.
    package enum Note: String, Sendable, CaseIterable {
        /// The Mac is about to sleep.
        case willSleep
        /// The Mac woke.
        case didWake
        /// The network path went.
        case pathLost
        /// The network path came back.
        case pathRestored
    }
}
