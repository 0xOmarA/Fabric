internal import Foundation

/// The kernel calls the harness's process and file plumbing needs, in one unsafe island of BB 1.6.
///
/// Each call fills a C structure through a pointer or takes C strings: `proc_pidinfo(PROC_PIDTBSDINFO)` reads a
/// process's state from the kernel instead of spawning `ps` for it; `waitid(P_PID, …, WNOWAIT)` blocks until a child
/// stops, continues or exits, so a stop or resume is awaited instead of polled; `clonefile(2)` clones a template
/// database folder in one call instead of spawning `cp -c -R`; `proc_listchildpids` lists a process's children into a
/// buffer instead of spawning `ps`; `kevent` registers and waits for a process's fork through a `struct kevent`, so a
/// test waits for a process another one started as an event; `connect`, `poll`, `send`, `recv`, `getsockname` and
/// `setsockopt` take a `sockaddr_in`, a `pollfd`, byte buffers and option values through pointers, so the harness's raw
/// loopback clients (`LoopbackConnection`) reach a port on a socket of their own. The values leave the file as plain
/// Swift enums.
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
    /// Connects a new TCP socket to `127.0.0.1:port` from a port the kernel picks, without `SIGPIPE` and
    /// non-blocking, in one connect that is never retried: the socket and its local port, or, with the socket closed,
    /// `refused` when nothing listens on the port and `failed` for any other failure. The connect itself blocks the
    /// calling thread until the kernel decided it.
    static func connectLoopback(to port: UInt16) -> LoopbackConnectOutcome {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            return .failed
        }
        var noSignal: Int32 = 1
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard unsafe setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0,
            fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) == 0
        else {
            close(descriptor)
            return .failed
        }
        let started = withUnsafePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { unsafe connect(descriptor, $0, length) }
        }
        let failure = started == 0 ? 0 : errno == EINPROGRESS || errno == EINTR ? connectFailure(descriptor) : errno
        guard failure == 0, let local = localPort(of: descriptor) else {
            close(descriptor)
            return failure == ECONNREFUSED ? .refused : .failed
        }
        return .connected(LoopbackSocket(descriptor: descriptor, localPort: local))
    }

    /// Blocks the calling thread until the connect `socket` started is decided, and returns its error: 0 when it
    /// succeeded.
    private static func connectFailure(_ socket: Int32) -> Int32 {
        var watched = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
        while unsafe poll(&watched, 1, -1) < 0 {
            guard errno == EINTR else {
                return errno
            }
        }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        return unsafe getsockopt(socket, SOL_SOCKET, SO_ERROR, &failure, &length) == 0 ? failure : errno
    }

    /// The port of `127.0.0.1` that `socket` is bound to.
    private static func localPort(of socket: Int32) -> UInt16? {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { unsafe getsockname(socket, $0, &length) }
        }
        return named == 0 ? UInt16(bigEndian: address.sin_port) : nil
    }

    /// Blocks the calling thread until `socket` can be read, or with `writing` also written, or has ended; `nil` when
    /// the wait itself failed. An ended connection counts as both, so the next read or write sees the end.
    static func awaitTransfer(on socket: Int32, writing: Bool) -> SocketReadiness? {
        var watched = pollfd(fd: socket, events: Int16(POLLIN) | (writing ? Int16(POLLOUT) : 0), revents: 0)
        while unsafe poll(&watched, 1, -1) < 0 {
            guard errno == EINTR else {
                return nil
            }
        }
        let ended = watched.revents & Int16(POLLERR | POLLHUP) != 0
        return SocketReadiness(
            readable: ended || watched.revents & Int16(POLLIN) != 0, writable: ended || watched.revents & Int16(POLLOUT) != 0)
    }

    /// Writes as much of `bytes` from `offset` on as `socket` takes now.
    static func transmit(_ bytes: [UInt8], from offset: Int, on socket: Int32) -> SocketSend {
        let sent = bytes.withUnsafeBytes { unsafe send(socket, $0.baseAddress.map { unsafe $0 + offset }, bytes.count &- offset, 0) }
        guard sent < 0 else {
            return .sent(sent)
        }
        return errno == EAGAIN || errno == EINTR ? .wouldBlock : .failed
    }

    /// Reads what arrived on `socket`, up to 64 KiB.
    static func receive(on socket: Int32) -> SocketReceive {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let count = chunk.withUnsafeMutableBytes { unsafe recv(socket, $0.baseAddress, $0.count, 0) }
        guard count <= 0 else {
            return .received(Array(chunk.prefix(count)))
        }
        return count < 0 && (errno == EAGAIN || errno == EINTR) ? .wouldBlock : .ended
    }

    /// Closes `socket`; `resetting` closes it with a reset, so its port is free at once (no `TIME_WAIT`, no
    /// `LAST_ACK`).
    static func closeSocket(_ socket: Int32, resetting: Bool) {
        if resetting {
            var abort = linger(l_onoff: 1, l_linger: 0)
            _ = unsafe setsockopt(socket, SOL_SOCKET, SO_LINGER, &abort, socklen_t(MemoryLayout<linger>.size))
        }
        close(socket)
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

/// How a connect to a loopback port ended (`KernelCalls.connectLoopback(to:)`).
enum LoopbackConnectOutcome: Sendable, Equatable {
    /// The socket is connected.
    case connected(LoopbackSocket)
    /// Nothing listens on the port: the kernel refused the connect (`ECONNREFUSED`).
    case refused
    /// The socket could not be made, or the connect failed for another reason.
    case failed
}

/// A connected loopback socket (`KernelCalls.connectLoopback(to:)`).
struct LoopbackSocket: Sendable, Equatable {
    /// The socket, non-blocking.
    let descriptor: Int32
    /// The port of `127.0.0.1` the kernel picked for it.
    let localPort: UInt16
}

/// What a socket can do now (`KernelCalls.awaitTransfer(on:writing:)`).
struct SocketReadiness: Sendable, Equatable {
    /// A read finds bytes or the end.
    let readable: Bool
    /// A write takes bytes or finds the end.
    let writable: Bool
}

/// How a write to a socket went (`KernelCalls.transmit(_:from:on:)`).
enum SocketSend: Sendable, Equatable {
    /// This many bytes went out.
    case sent(Int)
    /// The socket took nothing now.
    case wouldBlock
    /// The connection is closed or reset.
    case failed
}

/// How a read from a socket went (`KernelCalls.receive(on:)`).
enum SocketReceive: Sendable, Equatable {
    /// These bytes arrived.
    case received([UInt8])
    /// Nothing arrived yet.
    case wouldBlock
    /// The other side closed the connection, or it failed.
    case ended
}

/// The result of a `clonefile(2)` call.
enum CloneOutcome: Sendable, Equatable {
    /// The clone exists.
    case cloned
    /// The call failed; `reason` names the `errno` and the system's text for it.
    case failed(reason: String)
}
