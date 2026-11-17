package import Foundation
internal import Synchronization

/// The URL sessions of every harness client in this process (`HarnessHTTP`): one at a time per server and client shape,
/// shared by all of that client's requests, so the requests of a test process to one server take turns on a few
/// kept-alive connections instead of opening one each.
///
/// 2026-11-16: with a session of its own for every request, every harness request opened a connection and closed it
/// first, leaving its local port in TIME_WAIT for 30 s. Two system suites and ten other test jobs together used up the
/// Mac's 16,384 short-lived ports (49152 to 65535): connections to the test server failed with EADDRNOTAVAIL ("Can't
/// assign requested address", `_kCFStreamErrorCodeKey=49`, NSURLErrorDomain -1004), the Python peers could not connect,
/// and listeners could not bind. Nothing here depends on the Mac's network settings.
///
/// A session serves new requests for `lifetime` (15 s), then the next request gets a new one and the old one ends once
/// its requests are answered, closing its connections. So no request is sent on a connection idle for longer than the
/// lifetime, well under the 30 s after which tuwunel closes an idle kept-alive connection (hyper's header-read timeout):
/// the race that made each request take a connection of its own (2026-11-15, -1005 on `POST /register`) cannot happen. At
/// most `connectionsPerServer` connections of a session are open to one server at once, a bound on what a burst of
/// requests opens; the rest wait for a free one.
///
/// ```swift
/// let session = HarnessSessions.shared.session(for: baseURL, userAgent: nil, timeout: .seconds(300))
/// let opened = HarnessSessions.shared.connectionsOpened
/// ```
package final class HarnessSessions: Sendable {
    /// The sessions of this process's harness clients.
    package static let shared = HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16, now: processTime())

    /// The time since the first reading, on the real clock: the server whose idle close the lifetime keeps under runs
    /// on it.
    private static func processTime() -> @Sendable () -> Duration {
        let origin = ContinuousClock.now
        return { origin.duration(to: .now) }
    }

    /// How long a session takes new requests.
    package let lifetime: Duration
    /// The most connections a session opens to one server at once.
    package let connectionsPerServer: Int
    /// The time a session's age is read on, as the time since any fixed origin.
    private let now: @Sendable () -> Duration
    /// The current session of each server and client shape, and when it was opened.
    private let current = Mutex<[Shape: Opened]>([:])
    /// The connections and requests the sessions' own metrics counted.
    private let counter = ConnectionCounter()

    /// Sessions that serve new requests for `lifetime` read on `now`, with at most `connectionsPerServer` connections to
    /// one server at once.
    package init(lifetime: Duration, connectionsPerServer: Int, now: @escaping @Sendable () -> Duration) {
        self.lifetime = lifetime
        self.connectionsPerServer = connectionsPerServer
        self.now = now
    }

    /// The session for a request to `baseURL`'s server by a client with `userAgent` and `timeout`: the current one, or a
    /// new one when it is `lifetime` old, the old one ending once its requests are answered.
    package func session(for baseURL: URL, userAgent: String?, timeout: Duration) -> URLSession {
        let shape = Shape(origin: Self.origin(of: baseURL), userAgent: userAgent, timeout: timeout)
        let instant = now()
        let (session, retired) = current.withLock { sessions -> (URLSession, URLSession?) in
            if let open = sessions[shape], instant - open.since < lifetime {
                return (open.session, nil)
            }
            let fresh = URLSession(configuration: configuration(for: shape), delegate: counter, delegateQueue: nil)
            let old = sessions.updateValue(Opened(session: fresh, since: instant), forKey: shape)
            return (fresh, old?.session)
        }
        retired?.finishTasksAndInvalidate()
        return session
    }

    /// The connections the sessions opened so far: each network load the system did not send on a connection it kept.
    package var connectionsOpened: Int {
        counter.counts.withLock { $0.connections }
    }

    /// The requests the sessions sent so far over the network.
    package var requestsSent: Int {
        counter.counts.withLock { $0.requests }
    }

    /// An ephemeral configuration (no cookies or caches between tests) for `shape`.
    private func configuration(for shape: Shape) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = shape.timeout.fractionalSeconds
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = connectionsPerServer
        if let userAgent = shape.userAgent {
            configuration.httpAdditionalHeaders = ["User-Agent": userAgent]
        }
        return configuration
    }

    /// `scheme://host:port` of `url`.
    private static func origin(of url: URL) -> String {
        "\(url.scheme ?? "")://\(url.host() ?? ""):\(url.port.map(String.init) ?? "")"
    }

    /// A server and the shape of the client that asks.
    private struct Shape: Hashable {
        /// `scheme://host:port`.
        let origin: String
        /// The `User-Agent` that replaces the system's, if any.
        let userAgent: String?
        /// How long a request may wait for its answer.
        let timeout: Duration
    }

    /// A session and when it was opened.
    private struct Opened {
        /// The session.
        let session: URLSession
        /// When it was opened.
        let since: Duration
    }
}

/// Counts what the sessions' task metrics report: every network load, and the ones on a connection not kept from an
/// earlier request.
private final class ConnectionCounter: NSObject, URLSessionTaskDelegate, Sendable {
    /// The counts.
    let counts = Mutex<(connections: Int, requests: Int)>((0, 0))

    /// Counts the network loads of a finished task.
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let loads = metrics.transactionMetrics.filter { $0.resourceFetchType == .networkLoad }
        let opened = loads.filter { !$0.isReusedConnection }.count
        counts.withLock { counts in
            counts.requests &+= loads.count
            counts.connections &+= opened
        }
    }
}
