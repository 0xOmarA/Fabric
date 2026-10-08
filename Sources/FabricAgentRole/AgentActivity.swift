package import FabricSync
package import Foundation
internal import Synchronization

/// The headless role's App Nap rule (PN 1.2.4): no assertion while idle, and one
/// `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)` around each sync batch and each
/// reconciler pass, ended with `endActivity(_:)` when the work returns. The agent runs at policy `.prohibited` with no
/// window, which App Nap may otherwise throttle in the middle of a batch; the option still lets an idle Mac sleep.
///
/// ```swift
/// let environment = RuntimeEnvironment(..., activity: ProcessActivityAssertions())
/// ```
package struct ProcessActivityAssertions: ActivityAssertions {
    /// The options every activity is begun with: user-initiated work that still lets an idle Mac sleep.
    package static let options: ProcessInfo.ActivityOptions = .userInitiatedAllowingIdleSystemSleep

    /// Where activities begin and end: `ProcessInfo.processInfo` in the agent, a recording host in tests.
    package let host: any ProcessActivityHost

    /// Assertions over `host` (the process's own `ProcessInfo` unless a test passes another).
    package init(host: any ProcessActivityHost = ProcessInfo.processInfo) {
        self.host = host
    }

    /// Begins a process activity for `work`.
    package func begin(_ work: AssertedWork) -> any HeldActivity {
        ProcessActivity(token: host.beginActivity(options: Self.options, reason: work.reason), host: host)
    }
}

/// One process activity, ended once.
package final class ProcessActivity: HeldActivity {
    /// The host that began the activity and ends it.
    private let host: any ProcessActivityHost
    /// The activity's token until it ends.
    private let state: Mutex<ProcessActivityState>

    /// An activity holding `token`, begun by `host`.
    init(token: sending any NSObjectProtocol, host: any ProcessActivityHost) {
        self.host = host
        state = Mutex(.held(token))
    }

    /// Ends the activity; a second call finds it ended and does nothing.
    package func end() {
        state.withLock { state in
            guard case .held(let token) = state else {
                return
            }
            host.endActivity(token)
            state = .ended
        }
    }
}

/// Begins and ends process activities: `ProcessInfo`'s two calls, named so a test can stand in for them and see each
/// begin and end the agent makes.
package protocol ProcessActivityHost: AnyObject, Sendable {
    /// Begins an activity with `options` and `reason`; returns its token.
    func beginActivity(options: ProcessInfo.ActivityOptions, reason: String) -> any NSObjectProtocol
    /// Ends the activity `token` names.
    func endActivity(_ activity: any NSObjectProtocol)
}

/// The agent's activity host: the process's own `ProcessInfo`, whose two activity calls already have these shapes.
extension ProcessInfo: ProcessActivityHost {}

/// Whether a process activity is still held.
private enum ProcessActivityState {
    /// Held, with the token `beginActivity` returned.
    case held(any NSObjectProtocol)
    /// Ended.
    case ended
}
