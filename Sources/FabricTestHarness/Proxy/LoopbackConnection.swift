/// One TCP connection to a loopback port on a BSD socket of its own: the transport of the harness's raw clients
/// (`StrayRequest`, and the integration tests' `RawUpload`).
///
/// Not an `NWConnection`: once a Network.framework listener of this process has accepted a connection that came from
/// port P, every `NWConnection` of the process to `127.0.0.1:P` waits with `EADDRINUSE`, whether or not anything
/// listens there, for minutes at least, and restarting it only fails again. Heavy loopback traffic recycles ephemeral
/// ports within seconds, so the port the kernel gives a server is often such a former peer port, and a raw client on
/// Network.framework then never reached it (the canned upstream's stray tests flaked so). The kernel's own connect
/// (`KernelCalls.connectLoopback(to:)`) picks a source port no socket holds and reaches P, or is refused at once when
/// nothing listens there; it is made once and never retried.
///
/// Every call blocks its thread until the kernel answers, with no deadline: a client runs the connection on a queue of
/// its own, never on the cooperative pool.
package final class LoopbackConnection {
    /// The socket.
    private let socket: Int32
    /// The port of `127.0.0.1` the kernel picked for this end.
    package let localPort: UInt16
    /// Whether the socket is still open.
    private var open = true

    /// The connection on `connected`.
    private init(_ connected: LoopbackSocket) {
        socket = connected.descriptor
        localPort = connected.localPort
    }

    /// Connects to `127.0.0.1:port` with one connect of the kernel: the open connection, or why there is none.
    package static func connect(to port: UInt16) -> LoopbackConnecting {
        switch KernelCalls.connectLoopback(to: port) {
        case .connected(let connected): .open(LoopbackConnection(connected))
        case .refused: .refused
        case .failed: .failed
        }
    }

    deinit {
        if open {
            KernelCalls.closeSocket(socket, resetting: false)
        }
    }

    /// Writes `bytes` while it reads, and returns what arrived once `enough` holds for it, the other side closed the
    /// connection, or the connection failed. A failed write ends only the writing: an answer the other side sent
    /// before it reset the connection is still read.
    package func exchange(sending bytes: [UInt8], until enough: ([UInt8]) -> Bool = { _ in false }) -> [UInt8] {
        var received: [UInt8] = []
        var written = 0
        while let ready = KernelCalls.awaitTransfer(on: socket, writing: written < bytes.count) {
            if written < bytes.count, ready.writable {
                switch KernelCalls.transmit(bytes, from: written, on: socket) {
                case .sent(let count): written += count
                case .wouldBlock: break
                case .failed: written = bytes.count
                }
            }
            if ready.readable {
                switch KernelCalls.receive(on: socket) {
                case .received(let chunk):
                    received += chunk
                    if enough(received) {
                        return received
                    }
                case .wouldBlock:
                    break
                case .ended:
                    return received
                }
            }
        }
        return received
    }

    /// Closes the connection with a reset, so its port is free at once: no `TIME_WAIT` or `LAST_ACK` holds it.
    package func reset() {
        guard open else {
            return
        }
        KernelCalls.closeSocket(socket, resetting: true)
        open = false
    }
}

/// How a connect to a loopback port ended (`LoopbackConnection.connect(to:)`).
package enum LoopbackConnecting {
    /// The connection is open.
    case open(LoopbackConnection)
    /// Nothing listens on the port: the kernel refused the connect at once (`ECONNREFUSED`).
    case refused
    /// The socket could not be made, or the connect failed for another reason.
    case failed
}
