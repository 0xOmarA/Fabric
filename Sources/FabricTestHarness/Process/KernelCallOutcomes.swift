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

/// Why the transient pages could not be used; every failure throws, so a test never measures a peak that was not
/// made or a release that did not happen.
package enum TransientPagesFailure: Error, Sendable, Equatable {
    /// The request asked for no memory, which raises no peak.
    case emptyRequest
    /// `mmap` failed with this `errno`.
    case unmappable(errno: Int32)
    /// `munmap` failed with this `errno`, so the pages were not given back.
    case unreleasable(errno: Int32)
}
