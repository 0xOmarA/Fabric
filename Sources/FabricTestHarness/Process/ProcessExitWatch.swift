internal import Foundation
internal import Synchronization

/// Waits for processes that are not this process's children to exit, as kernel events (ES 1.13.1).
///
/// The lifeline's real-kill test starts a server and its peers in an exit-test child, which then dies; those processes
/// were the child's, so this process can neither wait for them nor read their exit. A process event source
/// (`kqueue`'s `NOTE_EXIT`) fires when one ends; one that ended before the source was registered is found in the
/// kernel's process table (`ProcessStatus.gone`, which also covers a zombie nobody reaped yet). Nothing polls and
/// there is no deadline: a process that never ends is the hang the test reports.
package enum ProcessExitWatch {
    /// Returns once every process in `pids` has exited, with the pids seen gone (all of them).
    package static func exits(of pids: [Int32]) async -> Set<Int32> {
        var gone: Set<Int32> = []
        for pid in pids {
            await exit(of: pid)
            gone.insert(pid)
        }
        return gone
    }

    /// Returns once process `pid` has exited.
    private static func exit(of pid: Int32) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
            source.setEventHandler {
                source.cancel()
                once.resume()
            }
            source.activate()
            if ProcessStatus.of(pid) == .gone {
                source.cancel()
                once.resume()
            }
        }
    }
}

/// A continuation that both the exit event and the process-table check may resume; only the first does.
private final class ResumeOnce: Sendable {
    /// The continuation until it is resumed.
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>

    /// Holds `continuation`.
    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = Mutex(continuation)
    }

    /// Resumes the continuation the first time; later calls do nothing.
    func resume() {
        continuation.withLock { held in
            defer { held = nil }
            return held
        }?.resume()
    }
}
