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
/// requests are answered, closing its connections, so a read seldom meets tuwunel's idle close. A session can have
/// up to `connectionsPerServer` connections to one server at once. URLSession can close sockets and open replacements
/// during a burst, so the total opened can exceed that concurrent limit.
///
/// Separate write sessions cannot share URLSession's per-host limit. A FIFO per origin caps direct writes across
/// client shapes. On 2026-11-19 a burst to one farm listener reset fresh TCP connections before they sent HTTP,
/// including a createRoom. A fault proxy caps its upstream exchanges itself, so client requests parked at the proxy
/// do not occupy a write slot. Reads, including long polls, do not occupy write slots.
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
    /// The in-flight writes and their waiting callers, shared by every client shape.
    private let writes = HarnessWriteSlots()
    /// The connections and requests the sessions' own metrics counted.
    private let counter: ConnectionCounter

    /// Sessions that serve new requests for `lifetime` read on `now`, with at most `connectionsPerServer` connections to
    /// one server at once. `observeConnection` sees each network transaction in the session's task metrics.
    package init(
        lifetime: Duration, connectionsPerServer: Int,
        observeConnection: (@Sendable (ObjectIdentifier, URLSessionTaskTransactionMetrics) -> Void)? = nil,
        now: @escaping @Sendable () -> Duration
    ) {
        self.lifetime = lifetime
        self.connectionsPerServer = max(1, connectionsPerServer)
        self.now = now
        counter = ConnectionCounter(observeConnection: observeConnection)
    }

    /// Sends `request` to `baseURL`'s server for a client with `userAgent` and `timeout`: a `GET` on the current session,
    /// or on a new one when it is `lifetime` old, the old one ending once its requests are answered; any other request on
    /// a session of its own, ended once it is answered. Throws what URLSession reports (a `URLError`; `.cancelled` when
    /// the calling task is cancelled, before or while the request is sent).
    package func data(for request: URLRequest, to baseURL: URL, userAgent: String?, timeout: Duration) async throws -> (Data, URLResponse) {
        let shape = Shape(origin: Self.origin(of: baseURL), userAgent: userAgent, timeout: timeout)
        if !Self.isPooled(request) {
            if ProxyHost.serves(baseURL) {
                return try await write(request, shape: shape)
            }
            return try await writes.withSlot(for: shape.origin, limit: connectionsPerServer) {
                try await self.write(request, shape: shape)
            }
        }
        return try await Self.load { started, continuation in
            let instant = self.now()
            self.current.withLock { sessions in
                let session: URLSession
                if let open = sessions[shape], instant - open.since < self.lifetime {
                    session = open.session
                } else {
                    session = URLSession(configuration: self.configuration(for: shape), delegate: self.counter, delegateQueue: nil)
                    // Under the lock: no other request can be making a task on the old session now.
                    sessions.updateValue(Opened(session: session, since: instant), forKey: shape)?.session.finishTasksAndInvalidate()
                }
                started.keep(Self.startedTask(request, on: session, answering: continuation))
            }
        }
    }

    /// The most writes admitted at once to any one origin on these sessions.
    var peakConcurrentWrites: Int {
        writes.peak
    }

    /// Sends on a fresh connection and asks the listener to close it after the answer.
    private func write(_ request: URLRequest, shape: Shape) async throws -> (Data, URLResponse) {
        let own = URLSession(configuration: configuration(for: shape), delegate: counter, delegateQueue: nil)
        var closing = request
        closing.setValue("close", forHTTPHeaderField: "Connection")
        return try await Self.load { started, continuation in
            started.keep(Self.startedTask(closing, on: own, answering: continuation))
            own.finishTasksAndInvalidate()
        }
    }

    /// Runs a URLSession task that may be cancelled before or after it starts.
    private static func load(
        _ start: (StartedTask, CheckedContinuation<(Data, URLResponse), any Error>) -> Void
    ) async throws -> (Data, URLResponse) {
        let started = StartedTask()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(started, continuation)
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

/// Limits fresh connections before a request creates its URLSession. A slot stays held until the request finishes.
private final class HarnessWriteSlots: Sendable {
    /// The slots and their census. The cancellation handler can remove a waiter synchronously.
    private let state = Mutex(State())

    /// The most slots held at one origin, for the harness's burst tests.
    var peak: Int {
        state.withLock { $0.peak }
    }

    /// Runs one write once the server has room for it. Cancellation removes a queued write without opening a socket.
    func withSlot<Answer: Sendable>(
        for origin: String, limit: Int, _ write: @Sendable () async throws -> Answer
    ) async throws -> Answer {
        let id = UUID()
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let immediate = state.withLock { state -> Bool? in
                    guard !Task.isCancelled else {
                        return false
                    }
                    if state.origins[origin, default: Lane()].active < limit {
                        state.origins[origin, default: Lane()].active += 1
                        state.peak = max(state.peak, state.origins[origin, default: Lane()].active)
                        return true
                    }
                    state.origins[origin, default: Lane()].waiting.append(Waiter(id: id, grant: continuation))
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                }
            }
        } onCancel: {
            self.cancel(id, at: origin)
        }
        guard granted else {
            throw URLError(.cancelled)
        }
        defer { release(at: origin) }
        guard !Task.isCancelled else {
            throw URLError(.cancelled)
        }
        return try await write()
    }

    /// Cancels a caller that is still waiting. A caller that was granted a slot releases it itself.
    private func cancel(_ id: UUID, at origin: String) {
        let waiter = state.withLock { state -> Waiter? in
            guard let index = state.origins[origin]?.waiting.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return state.origins[origin]?.waiting.remove(at: index)
        }
        waiter?.grant.resume(returning: false)
    }

    /// Passes the slot directly to the oldest waiter, or removes the origin when its final write finishes.
    private func release(at origin: String) {
        let next = state.withLock { state -> Waiter? in
            guard let active = state.origins[origin]?.active else {
                return nil
            }
            if state.origins[origin]?.waiting.isEmpty == false {
                return state.origins[origin]?.waiting.removeFirst()
            }
            if active == 1 {
                state.origins[origin] = nil
            } else {
                state.origins[origin]?.active -= 1
            }
            return nil
        }
        next?.grant.resume(returning: true)
    }

    /// The occupied slots and the writes queued behind them.
    private struct State {
        /// The lane of each origin with a write in progress.
        var origins: [String: Lane] = [:]
        /// The most slots held at one origin so far.
        var peak = 0
    }

    /// The writes active or waiting for one listener.
    private struct Lane {
        /// The number of slots in use.
        var active = 0
        /// Arrival order.
        var waiting: [Waiter] = []
    }

    /// A caller that is waiting to get a slot.
    private struct Waiter {
        /// The identifier used to remove a cancelled caller.
        let id: UUID
        /// True when a slot is granted and false when the caller cancelled while queued.
        let grant: CheckedContinuation<Bool, Never>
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
    /// An optional observer for a test that needs the session and socket details behind the counts.
    private let observeConnection: (@Sendable (ObjectIdentifier, URLSessionTaskTransactionMetrics) -> Void)?

    /// Counts task metrics and optionally reports the network transactions.
    init(observeConnection: (@Sendable (ObjectIdentifier, URLSessionTaskTransactionMetrics) -> Void)?) {
        self.observeConnection = observeConnection
    }

    /// Counts the network loads of a finished task.
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let loads = metrics.transactionMetrics.filter { $0.resourceFetchType == .networkLoad }
        let opened = loads.filter { !$0.isReusedConnection }.count
        counts.withLock { counts in
            counts.requests &+= loads.count
            counts.connections &+= opened
        }
        if let observeConnection {
            for load in loads {
                observeConnection(ObjectIdentifier(session), load)
            }
        }
    }
}
