import Foundation

import FabricTestHarness

/// An upload over a connection of its own that reads the answer while it writes the body.
///
/// A server that refuses a body over its request limit answers once it has read the limit and closes the connection on
/// the rest, so a client that reads only after writing everything may find the connection reset before it reads the
/// answer. Reading from the start makes the status line the outcome, whether or not the last bytes could be written.
///
/// It goes over a `LoopbackConnection`, which reaches a port that Network.framework would refuse this process, and
/// ends only on events: the status line arriving, the kernel refusing its one connect because nothing listens, or the
/// connection ending first. An answer that never comes is a hang the runner's watchdog reports with this wait
/// (`PendingWaits`).
enum RawUpload {
    /// Sends `POST path` with a body of `bodyBytes` zero bytes, authenticated with `token`, to the loopback port of
    /// `url`, and returns the status line's outcome once it arrived or the connection ended, or at once when the
    /// connect was refused.
    static func send(path: String, bodyBytes: Int, token: String, to url: URL) async -> UploadOutcome {
        guard let port = url.port.flatMap({ UInt16(exactly: $0) }) else {
            return .noAnswer
        }
        let head = """
            POST \(path) HTTP/1.1\r
            Host: 127.0.0.1:\(port)\r
            Authorization: Bearer \(token)\r
            Content-Type: application/octet-stream\r
            Content-Length: \(bodyBytes)\r
            Connection: close\r
            \r

            """
        let request = Array(head.utf8) + [UInt8](repeating: 0, count: bodyBytes)
        let queue = DispatchQueue(label: "fabric.raw-upload")
        return await PendingWaits.shared.awaiting("127.0.0.1:\(port) to answer the upload POST \(path)") {
            await withCheckedContinuation { (continuation: CheckedContinuation<UploadOutcome, Never>) in
                queue.async {
                    let outcome: UploadOutcome =
                        switch LoopbackConnection.connect(to: port) {
                        case .open(let connection):
                            UploadOutcome(received: connection.exchange(sending: request) { $0.contains(UInt8(ascii: "\r")) })
                        case .refused: .refused
                        case .failed: .noAnswer
                        }
                    continuation.resume(returning: outcome)
                }
            }
        }
    }
}

/// How a `RawUpload` ended.
enum UploadOutcome: Sendable, Equatable {
    /// The server answered with this status.
    case answered(status: Int)
    /// Nothing listens on the port: the kernel refused the connect at once.
    case refused
    /// The connection failed or ended before a status line arrived.
    case noAnswer

    /// The outcome the status line among `received` shows.
    init(received: [UInt8]) {
        let line = String(decoding: received.prefix { $0 != UInt8(ascii: "\r") }, as: UTF8.self).split(separator: " ")
        self = if line.count >= 2, line[0].hasPrefix("HTTP/"), let status = Int(line[1]) { .answered(status: status) } else { .noAnswer }
    }
}
