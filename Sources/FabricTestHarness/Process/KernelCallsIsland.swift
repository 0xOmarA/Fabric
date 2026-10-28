internal import Foundation

/// The kernel calls the harness's process and file plumbing needs, in one unsafe island of BB 1.6.
///
/// Each call fills a C structure through a pointer or takes C strings: `proc_pidinfo(PROC_PIDTBSDINFO)` reads a
/// process's state from the kernel instead of spawning `ps` for it; `waitid(P_PID, …, WNOWAIT)` blocks until a child
/// stops, continues or exits, so a stop or resume is awaited instead of polled; `clonefile(2)` clones a template
/// database folder in one call instead of spawning `cp -c -R`. The values leave the file as plain Swift enums.
enum KernelCalls {
    /// The state of process `pid` in the kernel's process table.
    static func status(of pid: Int32) -> ProcessStatus {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let filled = unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard filled == size else {
            return .gone
        }
        return switch info.pbi_status {
        case UInt32(SSTOP): .stopped
        case UInt32(SZOMB): .gone
        default: .running
        }
    }

    /// Blocks the calling thread until child `pid` reaches `change` or exits, without reaping it (`WNOWAIT`), so
    /// Foundation's own exit handling still sees the exit.
    ///
    /// Only a child of this process can be waited for; one that is already reaped answers `ChildStateOutcome.gone`.
    static func blockUntil(_ change: ChildStateChange, of pid: Int32) -> ChildStateOutcome {
        let state =
            switch change {
            case .stopped: WSTOPPED
            case .continued: WCONTINUED
            }
        var info = unsafe siginfo_t()
        while true {
            guard unsafe waitid(P_PID, id_t(pid), &info, state | WEXITED | WNOWAIT) == 0 else {
                guard errno == EINTR else {
                    return .gone
                }
                continue
            }
            return switch unsafe info.si_code {
            case CLD_STOPPED: .reached(.stopped)
            case CLD_CONTINUED: .reached(.continued)
            default: .gone
            }
        }
    }

    /// Clones the file or folder at `source` to `destination` (which must not exist) with `clonefile(2)`:
    /// copy-on-write on APFS, the whole tree in one call. Answers the system's text for the `errno` of a failure.
    static func clone(_ source: String, to destination: String) -> CloneOutcome {
        guard unsafe clonefile(source, destination, UInt32(CLONE_NOFOLLOW)) == 0 else {
            let code = errno
            let text = unsafe String(cString: strerror(code))
            return .failed(reason: "errno \(code): \(text)")
        }
        return .cloned
    }
}

/// The state changes of a child that `KernelCalls.blockUntil(_:of:)` waits for.
enum ChildStateChange: Sendable, Equatable {
    /// A signal stopped it (`SIGSTOP`).
    case stopped
    /// A stopped child runs again (`SIGCONT`).
    case continued
}

/// How a wait for a child's state change ended.
enum ChildStateOutcome: Sendable, Equatable {
    /// The child reached the state.
    case reached(ChildStateChange)
    /// The child exited (or was already reaped) instead.
    case gone
}

/// The result of a `clonefile(2)` call.
enum CloneOutcome: Sendable, Equatable {
    /// The clone exists.
    case cloned
    /// The call failed; `reason` names the `errno` and the system's text for it.
    case failed(reason: String)
}
