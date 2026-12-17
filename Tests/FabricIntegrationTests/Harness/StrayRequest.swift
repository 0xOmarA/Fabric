import FabricTestHarness
import Foundation

/// A request as a local process outside the test sends it to a loopback port: raw HTTP/1.1 naming the `Host` its
/// sender picks, with the headers it adds. Some local processes probe every new loopback port (Node's `fetch` of
/// `GET /` for `localhost:<port>`, with `Sec-Fetch-Mode: cors`); the harness's self-tests send this to prove that
/// their listeners keep such a request out of what a test counts, which URLSession cannot show because it always
/// names the URL's own host.
///
/// It goes over a `LoopbackConnection` of its own, which reaches a port that Network.framework would refuse this
/// process. It ends only on events: the other side closing after its answer, the kernel refusing its one connect
/// because nothing listens, or the connection failing first. No deadline gives up on it, so an answer that comes late
/// under load still arrives, and one that never comes is a hang the runner's watchdog reports with this wait
/// (`PendingWaits`).
enum StrayRequest {
    /// The headers Node's `fetch` adds to a probe, as one reached a test's listener.
    static let nodeFetch = ["User-Agent": "node", "Sec-Fetch-Mode": "cors", "Accept": "*/*", "Accept-Language": "*"]

    /// Sends `GET path` with `Host: authority` and `headers` to the loopback port of `url` on a connection of its own,
    /// and returns once the other side closed it, or at once when the connect was refused.
    static func send(path: String, authority: String, headers: [String: String] = [:], to url: URL) async -> StrayOutcome {
        guard let port = url.port.flatMap({ UInt16(exactly: $0) }) else {
            return .noAnswer
        }
        let fields = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = Array("GET \(path) HTTP/1.1\r\nHost: \(authority)\r\n\(fields)Connection: close\r\n\r\n".utf8)
        let queue = DispatchQueue(label: "fabric.stray-request")
        return await PendingWaits.shared.awaiting("127.0.0.1:\(port) to answer the stray GET \(path)") {
            await withCheckedContinuation { (continuation: CheckedContinuation<StrayOutcome, Never>) in
                queue.async {
                    let outcome: StrayOutcome =
                        switch LoopbackConnection.connect(to: port) {
                        case .open(let connection): StrayOutcome(received: connection.exchange(sending: head))
                        case .refused: .refused
                        case .failed: .noAnswer
                        }
                    continuation.resume(returning: outcome)
                }
            }
        }
    }
}

/// How a `StrayRequest` ended.
enum StrayOutcome: Sendable, Equatable {
    /// The other side answered with this status.
    case answered(status: Int)
    /// Nothing listens on the port: the kernel refused the connect at once.
    case refused
    /// The connection failed or closed before a status line arrived.
    case noAnswer

    /// The outcome the bytes received before the connection ended show.
    init(received: [UInt8]) {
        let statusLine = String(decoding: received.prefix { $0 != UInt8(ascii: "\r") }, as: UTF8.self)
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let status = Int(parts[1]) else {
            self = .noAnswer
            return
        }
        self = .answered(status: status)
    }
}
