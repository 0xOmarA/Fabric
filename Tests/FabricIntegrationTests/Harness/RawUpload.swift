import Foundation
import Network
import Synchronization

/// An upload over a connection of its own that reads the answer while it writes the body.
///
/// A server that refuses a body over its request limit answers once it has read the limit and closes the connection on
/// the rest, so a client that reads only after writing everything may find the connection reset before it reads the
/// answer. Reading from the start makes the status line the outcome, whether or not the last bytes could be written.
enum RawUpload {
    /// Sends `POST path` with a body of `bodyBytes` zero bytes, authenticated with `token`, to the loopback port of
    /// `url`, and returns the status line's outcome once it arrived or the connection ended.
    static func send(path: String, bodyBytes: Int, token: String, to url: URL) async -> UploadOutcome {
        guard let port = url.port.flatMap({ UInt16(exactly: $0) }).flatMap({ NWEndpoint.Port(rawValue: $0) }) else {
            return .noAnswer
        }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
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
        return await withCheckedContinuation { (continuation: CheckedContinuation<UploadOutcome, Never>) in
            let exchange = UploadExchange(connection: connection, continuation: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    exchange.receive()
                    connection.send(content: Data(head.utf8) + Data(count: bodyBytes), completion: .contentProcessed { _ in })
                case .waiting, .failed:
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

/// How a `RawUpload` ended.
enum UploadOutcome: Sendable, Equatable {
    /// The server answered with this status.
    case answered(status: Int)
    /// The connection ended before a status line arrived.
    case noAnswer
}

/// One upload's connection: it reads until a status line arrived or the connection ended, and resumes its waiter once.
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

    /// Reads until the status line is complete or the connection ends.
    func receive() {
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
    /// The bytes received so far.
    var received: [UInt8] = []
}
