package import Foundation
internal import Synchronization

/// The URL sessions of every harness client in this process (`HarnessHTTP`). A `GET` goes on the session of its server
/// and client shape, one at a time, so the reads of a test process to one server take turns on a few kept-alive
/// connections instead of opening one each. Every other request (`POST`, `PUT`, `DELETE`, with no exception) goes on a
/// connection of its own, never on one an earlier request left open.
///
/// Why only reads: when a server closes a kept-alive connection just as the client writes a request on it, the request
/// is lost. The system's client sends a `GET` again on a new connection by itself, but not a `POST` (or any request it
/// cannot repeat): that one fails with -1005 "The network connection was lost", and the client cannot know whether the
/// server acted on it. tuwunel closes an idle connection after 30 s, and Synapse, a fault proxy or a stand-in server
/// may close one at any moment, so no session lifetime makes a pooled connection safe for such a request (2026-11-15:
/// twenty registrations of one run failed so; 2026-11-17: `HarnessConnectionTests` failed so when every request was
/// pooled).
///
/// 2026-11-16: with a session of its own for every request, every harness request opened a connection and closed it
/// first, leaving its local port in TIME_WAIT for 30 s. Two system suites and ten other test jobs together used up the
/// Mac's 16,384 short-lived ports (49152 to 65535): connections to the test server failed with EADDRNOTAVAIL ("Can't
/// assign requested address", `_kCFStreamErrorCodeKey=49`, NSURLErrorDomain -1004), the Python peers could not connect,
/// and listeners could not bind. Nothing here depends on the Mac's network settings.
///
/// So a request on a connection of its own asks the server to close that connection after the answer (`Connection:
/// close`, which tuwunel and Synapse both honour). The server then closes first, and the 30 s TIME_WAIT is held on the
/// server's own port, not on one of the test process's short-lived ports. Measured 2026-11-18 on an integration slice
/// of 82 tests: at most 335 of the test process's ports waiting without the header, 42 with it (40 when every request
/// was pooled), and still no request on a connection another one used.
///
/// A session serves new reads for `lifetime` (15 s), then the next read gets a new one and the old one ends once its
/// requests are answered, closing its connections, so a read seldom meets tuwunel's idle close at all. At most
/// `connectionsPerServer` connections of a session are open to one server at once, a bound on what a burst of reads
/// opens; the rest wait for a free one.
///
/// A request's task is made and started under the same lock that retires a session, so no task is ever made on a
/// session already told to end: URLSession raises an Objective-C exception for that, which ends the whole test process
/// (2026-11-17, a request that got its session just before another request retired it).
///
/// ```swift
/// let (data, response) = try await HarnessSessions.shared.data(for: request, to: baseURL, userAgent: nil, timeout: .seconds(300))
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

    /// Sends `request` to `baseURL`'s server for a client with `userAgent` and `timeout`: a `GET` on the current session,
    /// or on a new one when it is `lifetime` old, the old one ending once its requests are answered; any other request on
    /// a session of its own, ended once it is answered. Throws what URLSession reports (a `URLError`; `.cancelled` when
    /// the calling task is cancelled, before or while the request is sent).
    package func data(for request: URLRequest, to baseURL: URL, userAgent: String?, timeout: Duration) async throws -> (Data, URLResponse) {
        let shape = Shape(origin: Self.origin(of: baseURL), userAgent: userAgent, timeout: timeout)
        let started = StartedTask()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), any Error>) in
                guard Self.isPooled(request) else {
                    let own = URLSession(configuration: configuration(for: shape), delegate: counter, delegateQueue: nil)
                    var closing = request
                    closing.setValue("close", forHTTPHeaderField: "Connection")
                    started.keep(Self.startedTask(closing, on: own, answering: continuation))
                    own.finishTasksAndInvalidate()
                    return
                }
                let instant = now()
                current.withLock { sessions in
                    let session: URLSession
                    if let open = sessions[shape], instant - open.since < lifetime {
                        session = open.session
                    } else {
                        session = URLSession(configuration: configuration(for: shape), delegate: counter, delegateQueue: nil)
                        // Under the lock: no other request can be making a task on the old session now.
                        sessions.updateValue(Opened(session: session, since: instant), forKey: shape)?.session.finishTasksAndInvalidate()
                    }
                    started.keep(Self.startedTask(request, on: session, answering: continuation))
                }
            }
        } onCancel: {
            started.cancel()
        }
    }

    /// Whether `request` may go on a kept-alive connection: a `GET`, which the system's client sends again on a new
    /// connection when the server closed the kept one under it.
    static func isPooled(_ request: URLRequest) -> Bool {
        (request.httpMethod ?? "GET") == "GET"
    }

    /// `request`'s task on `session`, started, its answer or failure passed to `continuation`.
    private static func startedTask(
        _ request: URLRequest, on session: URLSession, answering continuation: CheckedContinuation<(Data, URLResponse), any Error>
    ) -> URLSessionDataTask {
        let task = session.dataTask(with: request) { data, response, error in
            if let data, let response, error == nil {
                continuation.resume(returning: (data, response))
            } else {
                continuation.resume(throwing: error ?? URLError(.badServerResponse))
            }
        }
        task.resume()
        return task
    }

    /// The session a request for this server and client shape would take now, if one is open; a new one is made only by
    /// a request (`data(for:to:userAgent:timeout:)`).
    func currentSession(for baseURL: URL, userAgent: String?, timeout: Duration) -> URLSession? {
        let shape = Shape(origin: Self.origin(of: baseURL), userAgent: userAgent, timeout: timeout)
        return current.withLock { $0[shape]?.session }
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

/// A request's task once it is made, and whether its caller was cancelled: a cancel that comes before the task is
/// passed on when it is kept.
private final class StartedTask: Sendable {
    /// The task, and whether a cancel came.
    private let state = Mutex<(task: URLSessionDataTask?, cancelled: Bool)>((nil, false))

    /// Keeps `task`, cancelling it if a cancel came first.
    func keep(_ task: URLSessionDataTask) {
        let cancelled = state.withLock { state in
            state.task = task
            return state.cancelled
        }
        if cancelled {
            task.cancel()
        }
    }

    /// Cancels the task, now or once it is kept.
    func cancel() {
        let task = state.withLock { state in
            state.cancelled = true
            return state.task
        }
        task?.cancel()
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
