internal import Foundation

/// The kernel calls the harness's process and file plumbing needs, in one unsafe island of BB 1.6.
///
/// Each call fills a C structure through a pointer or takes C strings: `proc_pidinfo(PROC_PIDTBSDINFO)` reads a
/// process's state from the kernel instead of spawning `ps` for it; `waitid(P_PID, …, WNOWAIT)` blocks until a child
/// stops, continues or exits, so a stop or resume is awaited instead of polled; `clonefile(2)` clones a template
/// database folder in one call instead of spawning `cp -c -R`; `proc_listchildpids` lists a process's children into a
/// buffer instead of spawning `ps`; `kevent` registers and waits for a process's fork through a `struct kevent`, so a
/// test waits for a process another one started as an event. The values leave the file as plain Swift enums.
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

extension KernelCalls {
    /// The processes whose parent is `pid`, from the kernel's process table; empty for a process that is gone.
    static func children(of pid: Int32) -> [Int32] {
        var capacity = 64
        while true {
            var buffer = [Int32](repeating: 0, count: capacity)
            let bytes = Int32(truncatingIfNeeded: capacity * MemoryLayout<Int32>.size)
            let count = buffer.withUnsafeMutableBytes { unsafe proc_listchildpids(pid, $0.baseAddress, bytes) }
            guard count > 0 else {
                return []
            }
            /* A full buffer may have cut the list short; the next round asks with twice the room, up to more processes
               than one user may run. */
            guard Int(count) >= capacity, capacity < maximumChildren else {
                return Array(buffer.prefix(Int(count)))
            }
            capacity <<= 1
        }
    }

    /// The most children `children(of:)` lists, beyond the processes one user may run.
    private static let maximumChildren = 1 << 16

    /// Blocks the calling thread until process `pid`, which need not be a child of this one, has a child of its own:
    /// at once when it already has one, else at its next `fork` (a `NOTE_FORK` event), or until it exits.
    ///
    /// The fork event is registered before the children are listed, and the kernel links a new process into its
    /// table before it posts the parent's `NOTE_FORK`: a fork before the registration shows in the list, one after
    /// it wakes the wait, so none is missed and nothing polls.
    static func blockUntilForked(_ pid: Int32) -> ForkOutcome {
        let queue = kqueue()
        guard queue >= 0 else {
            return .unwatchable(reason: "kqueue: errno \(errno)")
        }
        defer { close(queue) }
        var change = unsafe kevent(
            ident: UInt(truncatingIfNeeded: pid), filter: Int16(truncatingIfNeeded: EVFILT_PROC),
            flags: UInt16(truncatingIfNeeded: EV_ADD | EV_CLEAR), fflags: forkEvent | exitEvent, data: 0, udata: nil)
        guard unsafe kevent(queue, &change, 1, nil, 0, nil) == 0 else {
            return errno == ESRCH ? .exited : .unwatchable(reason: "kevent register: errno \(errno)")
        }
        if children(of: pid).isEmpty == false {
            return .forked
        }
        while true {
            var event = unsafe kevent()
            let received = unsafe kevent(queue, nil, 0, &event, 1, nil)
            guard received >= 0 else {
                guard errno == EINTR else {
                    return .unwatchable(reason: "kevent wait: errno \(errno)")
                }
                continue
            }
            /* The fork event is the proof itself: the child may be gone again by the time anyone lists it. */
            if received == 1, unsafe event.fflags & forkEvent != 0 {
                return .forked
            }
            if received == 1, unsafe event.fflags & exitEvent != 0 {
                return .exited
            }
        }
    }
}

extension KernelCalls {
    /// The `NOTE_FORK` flag of a process event.
    fileprivate static let forkEvent = UInt32(truncatingIfNeeded: NOTE_FORK)
    /// The `NOTE_EXIT` flag of a process event.
    fileprivate static let exitEvent = UInt32(truncatingIfNeeded: NOTE_EXIT)
}

/// How a wait for a process's first child ended.
package enum ForkOutcome: Sendable, Equatable {
    /// The process has a child.
    case forked
    /// The process exited without one (or was gone already).
    case exited
    /// The kernel refused the event queue or the registration; `reason` names the call and its `errno`.
    case unwatchable(reason: String)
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
