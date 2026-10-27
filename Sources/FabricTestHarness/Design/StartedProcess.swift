internal import Foundation

/// One process a design run started (tuwunel, the fault proxy, a nio peer), by name and process identifier, so the
/// run can show afterwards that it stopped every one (DESIGN.md 5.4 step 7: the suite stops tuwunel, the proxy and
/// the peers at the end).
package struct StartedProcess: Sendable, Hashable {
    /// What the process is.
    package let name: String
    /// Its process identifier.
    package let processIdentifier: Int32

    /// A record of a started process.
    package init(name: String, processIdentifier: Int32) {
        self.name = name
        self.processIdentifier = processIdentifier
    }

    /// Whether a process with the identifier still exists: `kill` with signal 0 checks without sending anything, and
    /// a process of another user still counts (`EPERM`). The harness's processes are reaped by `Process`, so an
    /// exited one does not linger as a zombie.
    package var isRunning: Bool {
        kill(processIdentifier, 0) == 0 || errno == EPERM
    }
}
