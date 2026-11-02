import Foundation
import Network
import Synchronization

import FabricTestHarness

/// An upload over a connection of its own that reads the answer while it writes the body.
///
/// A server that refuses a body over its request limit answers once it has read the limit and closes the connection on
/// the rest, so a client that reads only after writing everything may find the connection reset before it reads the
/// answer. Reading from the start makes the status line the outcome, whether or not the last bytes could be written.
///
/// No deadline gives up on it: an answer that never comes is a hang the runner's watchdog reports with this wait
/// (`PendingWaits`). A connect that waits is restarted only when it found its source address pair still in use before
/// anything was sent (`WaitingConnect`); any other wait, such as the one a refused connect reports, ends the upload
/// without an answer.
enum RawUpload {
    /// Sends `POST path` with a body of `bodyBytes` zero bytes, authenticated with `token`, to the loopback port of
    /// `url`, and returns the status line's outcome once it arrived or the connection ended. With `sourcePort` the
    /// connection leaves from that port of `127.0.0.1`, so a test that holds the port makes the connect wait. Before
    /// each restart `WaitingConnect` asks for, `restarting` gets the connect's error and returns whether to go on:
    /// `false` ends the upload without an answer, so a test that sees a restart it does not expect stops the upload
    /// instead of letting it repeat.
    static func send(
        path: String, bodyBytes: Int, token: String, from sourcePort: UInt16? = nil, to url: URL,
        restarting: @escaping @Sendable (NWError) -> Bool = { _ in true }
    ) async -> UploadOutcome {
        guard let port = url.port.flatMap({ UInt16(exactly: $0) }).flatMap({ NWEndpoint.Port(rawValue: $0) }) else {
            return .noAnswer
        }
        let parameters = NWParameters.tcp
        if let sourcePort {
            guard let local = NWEndpoint.Port(rawValue: sourcePort) else {
                return .noAnswer
            }
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: local)
        }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: parameters)
        let head = """
            POST \(path) HTTP/1.1\r
            Host: 127.0.0.1:\(port.rawValue)\r
            Authorization: Bearer \(token)\r
            Content-Type: application/octet-stream\r
            Content-Length: \(bodyBytes)\r
            Connection: close\r
            \r

            """
        let queue = DispatchQueue(label: "fabric.raw-upload")
        return await PendingWaits.shared.awaiting("127.0.0.1:\(port.rawValue) to answer the upload POST \(path)") {
            await withCheckedContinuation { (continuation: CheckedContinuation<UploadOutcome, Never>) in
                let exchange = UploadExchange(connection: connection, continuation: continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        exchange.send(Data(head.utf8) + Data(count: bodyBytes))
                    case .waiting(let error):
                        exchange.waited(with: error, restarting: restarting)
                    case .failed:
                        exchange.finish()
                    case .setup, .preparing, .cancelled:
                        break
                    @unknown default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }
}

/// How a `RawUpload` ended.
enum UploadOutcome: Sendable, Equatable {
    /// The server answered with this status.
    case answered(status: Int)
    /// The connection ended before a status line arrived.
    case noAnswer
}

/// One upload's connection: it restarts a connect that waits before the request went out with its source address pair
/// in use, reads until a status line arrived or the connection ended while it writes, and resumes its waiter once.
private final class UploadExchange: Sendable {
    /// The connection.
    private let connection: NWConnection
    /// The waiter until resumed, and the bytes received so far.
    private let state: Mutex<UploadState>

    /// An exchange on `connection` resuming `continuation`.
    init(connection: NWConnection, continuation: CheckedContinuation<UploadOutcome, Never>) {
        self.connection = connection
        state = Mutex(UploadState(continuation: continuation))
    }

    /// Starts reading, then writes the request's bytes.
    func send(_ bytes: Data) {
        state.withLock { $0.sent = true }
        receive()
        connection.send(content: bytes, completion: .contentProcessed { _ in })
    }

    /// Reads until the status line is complete or the connection ends.
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            let lineComplete = self.state.withLock { state -> Bool in
                state.received.append(contentsOf: data ?? Data())
                return state.received.contains(UInt8(ascii: "\r"))
            }
            if lineComplete || isComplete || error != nil {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    /// Connects again when `WaitingConnect` restarts a connection waiting with `error` and `restarting` agrees, and
    /// ends the exchange otherwise.
    func waited(with error: NWError, restarting: @Sendable (NWError) -> Bool) {
        switch WaitingConnect(error, sent: state.withLock { $0.sent }) {
        case .restart where restarting(error):
            connection.restart()
        case .restart, .end:
            finish()
        }
    }

    /// Closes the connection and resumes the waiter with the status line received, unless an earlier end did.
    func finish() {
        connection.cancel()
        state.withLock { state in
            let line = String(decoding: state.received.prefix { $0 != UInt8(ascii: "\r") }, as: UTF8.self).split(separator: " ")
            let outcome: UploadOutcome =
                if line.count >= 2, line[0].hasPrefix("HTTP/"), let status = Int(line[1]) { .answered(status: status) } else { .noAnswer }
            state.continuation?.resume(returning: outcome)
            state.continuation = nil
        }
    }
}

/// The mutable part of an `UploadExchange`.
private struct UploadState {
    /// The waiter until resumed.
    var continuation: CheckedContinuation<UploadOutcome, Never>?
    /// Whether the request went out, after which a waiting connection ends.
    var sent = false
    /// The bytes received so far.
    var received: [UInt8] = []
}
