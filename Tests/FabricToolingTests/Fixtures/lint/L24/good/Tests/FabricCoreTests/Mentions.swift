import Foundation

/// Names the APIs only in comments, strings and other identifiers: `Process()`, `posix_spawn(`,
/// `TuwunelInstance.start(`, `.realLongPoll(reason:)`, `#expect(processExitsWith:)`.
enum Mentions {
    // let child = Process(); posix_spawn(nil, nil, nil, nil, nil, nil)
    /* TuwunelInstance.start(variant) and NSWorkspace.shared.openApplication(at: url) */
    /// A probe program that a test writes out: its spawn is text.
    static let program = "int main() { posix_spawn(&pid, path, 0, 0, argv, 0); Process(); }"
    /// The process's own information is no child.
    static let info = ProcessInfo.processInfo
    /// A type whose name ends in Process.
    static func peer() -> PeerProcess { PeerProcess() }
    /// A process typed but not built here.
    static func wait(for child: Process) { child.waitUntilExit() }
    /// An instance stopped, not started.
    static func stop(_ instance: TuwunelInstance) async { await instance.stop() }
    /// A long-poll count and a mode that is not the option.
    static func modes(_ listener: Listener) -> Int { listener.realLongPollCount + listener.mode.realLongPolls }
    /// An exit test's name in a string.
    static let exitTest = "processExitsWith: .success"
    /// The environment variable a comment names: FABRIC_MAX_SERVERS.
    static let slots = 4
}
