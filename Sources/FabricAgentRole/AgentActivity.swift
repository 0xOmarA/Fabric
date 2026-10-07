internal import FabricSync
internal import Foundation
internal import Synchronization

/// The headless role's App Nap rule (PN 1.2.4): no assertion while idle, and one
/// `ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)` around each sync batch and each
/// reconciler pass, ended with `endActivity(_:)` when the work returns. The agent runs at policy `.prohibited` with no
/// window, which App Nap may otherwise throttle in the middle of a batch; the option still lets an idle Mac sleep.
///
/// ```swift
/// let environment = RuntimeEnvironment(..., activity: ProcessActivityAssertions())
/// ```
struct ProcessActivityAssertions: ActivityAssertions {
    /// Begins a process activity for `work`.
    func begin(_ work: AssertedWork) -> any HeldActivity {
        ProcessActivity(token: ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: work.reason))
    }
}

/// One process activity, ended once.
final class ProcessActivity: HeldActivity {
    /// The activity's token until it ends.
    private let state: Mutex<ProcessActivityState>

    /// An activity holding `token`.
    init(token: sending any NSObjectProtocol) {
        state = Mutex(.held(token))
    }

    /// Ends the activity; a second call finds it ended and does nothing.
    func end() {
        state.withLock { state in
            guard case .held(let token) = state else {
                return
            }
            ProcessInfo.processInfo.endActivity(token)
            state = .ended
        }
    }
}

/// Whether a process activity is still held.
private enum ProcessActivityState {
    /// Held, with the token `beginActivity` returned.
    case held(any NSObjectProtocol)
    /// Ended.
    case ended
}
