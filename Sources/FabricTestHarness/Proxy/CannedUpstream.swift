package import FabricJSON
package import Foundation
package import Network
internal import Synchronization

/// An in-process HTTP/1.1 server on `127.0.0.1` that answers canned responses by route and logs every request it got:
/// the upstream of the fault proxy's own tests (ES 1.13.3).
///
/// The proxy's rules, log and counters need a server that answers, not tuwunel's behaviour, so their tests put this in
/// front of no real server: no server start, no registration, no pool slot. Its log is the server's view of what the
/// proxy forwarded, so "the server never saw it" and "the server got it once" are exact counts. Every answer carries a
/// fixed `Date` (`CannedResponse.fixedDate`) unless its route names its own, and closes its connection, and a request
/// no route matches is answered
/// 404 `M_UNRECOGNIZED`. Only requests for its own address count: any local process can reach a loopback port, and
/// some probe each new one, so a request whose `Host` is not `127.0.0.1:<port>` is answered 421 and never logged.
///
/// A request carrying a Fetch-metadata header (`Sec-Fetch-*`) is refused the same way whatever address it names:
/// browsers and Node's `fetch` send one on every request and no client of a test does (Deno's and Bun's `fetch` and
/// curl send none, so only the `Host` rule stops them). Both kinds of stray are listed apart in `strays`.
///
/// ```swift
/// let upstream = try await CannedUpstream.start(routes: [
///     CannedRoute(method: .get, path: "/_matrix/client/versions", response: .json(["versions": ["v1.11"]])),
/// ])
/// let proxy = try await FaultProxy.start(upstream: upstream.url, clock: .virtual)
/// ```
package final class CannedUpstream: Sendable {
    /// The address the proxy forwards to: `http://127.0.0.1:<port>`.
    package let url: URL
    /// The listening socket.
    private let listener: NWListener
    /// The routes, the request log and the open connections.
    private let ledger: CannedLedger

    /// The upstream listening on `listener` at `url`.
    private init(url: URL, listener: NWListener, ledger: CannedLedger) {
        self.url = url
        self.listener = listener
        self.ledger = ledger
    }

    /// Starts listening on an ephemeral loopback port with `routes`, checked in order, and returns once the port is
    /// bound.
    package static func start(routes: [CannedRoute] = []) async throws(HarnessFailure) -> CannedUpstream {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            /* NWListener(using:) throws NWError, whose text is the reason. */
            throw .portUnavailable(reason: "\(error)")
        }
        let queue = DispatchQueue(label: "fabric.canned-upstream")
        let ledger = CannedLedger(routes: routes)
        listener.newConnectionHandler = { connection in
            CannedExchange(connection: connection, ledger: ledger).start(on: queue)
        }
        let readiness = await withCheckedContinuation { (continuation: CheckedContinuation<ListenerReadiness, Never>) in
            let once = ReadinessOnce(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.resume(listener.port.map { .ready($0.rawValue) } ?? .failed("the listener has no port"))
                case .failed(let error):
                    once.resume(.failed("\(error)"))
                case .cancelled:
                    once.resume(.failed("the listener was cancelled"))
                case .setup, .waiting:
                    break
                @unknown default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        switch readiness {
        case .ready(let port):
            guard let url = URL(string: "http://127.0.0.1:\(port)") else {
                listener.cancel()
                throw .portUnavailable(reason: "port \(port) does not form a URL")
            }
            ledger.serve(authority: "127.0.0.1:\(port)")
            return CannedUpstream(url: url, listener: listener, ledger: ledger)
        case .failed(let reason):
            listener.cancel()
            throw .portUnavailable(reason: reason)
        }
    }

    /// Adds `route` after the existing ones.
    package func add(_ route: CannedRoute) {
        ledger.add(route)
    }

    /// Every request received so far, in arrival order.
    package var requests: [CannedRequest] {
        ledger.requests
    }

    /// The stray requests answered 421 so far, as `METHOD path`, in arrival order.
    package var strays: [String] {
        ledger.strays
    }

    /// Stops listening and closes every open connection.
    package func stop() {
        listener.cancel()
        ledger.closeConnections()
    }
}

/// One canned route: the requests it answers and its answer.
package struct CannedRoute: Sendable, Equatable {
    /// The method it answers; every method when `nil`.
    package let method: HTTPMethod?
    /// The exact request path, undecoded.
    package let path: String
    /// Query parameters the request must carry (others may be present).
    package let query: [String: String]
    /// The answer.
    package let response: CannedResponse

    /// A route answering `response` to requests of `method` (any when `nil`) for `path` that carry `query`.
    package init(method: HTTPMethod? = nil, path: String, query: [String: String] = [:], response: CannedResponse) {
        self.method = method
        self.path = path
        self.query = query
        self.response = response
    }

    /// Whether the route answers `request`.
    func answers(_ request: CannedRequest) -> Bool {
        (method.map { $0.rawValue == request.method } ?? true) && path == request.path
            && query.allSatisfy { request.query[$0.key] == $0.value }
    }
}

/// A canned answer.
package struct CannedResponse: Sendable, Equatable {
    /// The `Date` an answer carries when its headers name none, so a profile that shifts it rewrites a known value.
    package static let fixedDate = "Thu, 01 Jan 2026 00:00:00 GMT"

    /// The status code.
    package let status: Int
    /// Headers besides `Content-Length` and `Connection`. A `Date` among them, in any letter case, is sent as written
    /// instead of `fixedDate`: servers name it as they like (tuwunel sends `date`), and the proxy must find it either way.
    package let headers: [String: String]
    /// The body.
    package let body: [UInt8]

    /// An answer with these parts.
    package init(status: Int, headers: [String: String] = [:], body: [UInt8] = []) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// A JSON answer.
    package static func json(_ document: JSONValue, status: Int = 200) -> CannedResponse {
        CannedResponse(status: status, headers: ["Content-Type": "application/json"], body: document.encoded())
    }

    /// What a stray request (another authority than the upstream's own address, or a Fetch-metadata header) gets.
    static let misdirected = CannedResponse(status: 421, body: Array("not addressed to this upstream".utf8))

    /// What a request no route matches gets.
    static let unrouted = CannedResponse.json(["errcode": "M_UNRECOGNIZED", "error": "no canned route"], status: 404)

    /// The bytes on the wire.
    var wire: [UInt8] {
        var head = "HTTP/1.1 \(status) Canned\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !headers.keys.contains(where: { $0.lowercased() == "date" }) {
            head += "Date: \(Self.fixedDate)\r\n"
        }
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        return Array(head.utf8) + body
    }
}

/// One request the upstream received.
package struct CannedRequest: Sendable, Equatable {
    /// The method, as sent.
    package let method: String
    /// The path, undecoded.
    package let path: String
    /// The decoded query parameters.
    package let query: [String: String]
    /// The headers, names in lowercase.
    package let headers: [String: String]
    /// The body.
    package let body: [UInt8]
}

/// What the listener reported first.
private enum ListenerReadiness: Sendable {
    /// Bound to this port.
    case ready(UInt16)
    /// Failed for this reason.
    case failed(String)
}

/// Resumes the readiness wait once, with the first state that decides it.
private final class ReadinessOnce: Sendable {
    /// The continuation until it was resumed.
    private let continuation: Mutex<CheckedContinuation<ListenerReadiness, Never>?>

    /// Wraps `continuation`.
    init(_ continuation: CheckedContinuation<ListenerReadiness, Never>) {
        self.continuation = Mutex(continuation)
    }

    /// Resumes with `readiness` unless an earlier state did.
    func resume(_ readiness: ListenerReadiness) {
        continuation.withLock { pending in
            pending?.resume(returning: readiness)
            pending = nil
        }
    }
}

/// The routes, the log and the open connections, shared by the upstream and its connections' handlers.
private final class CannedLedger: Sendable {
    /// The mutable parts.
    private let state: Mutex<State>

    /// A ledger with `routes` and an empty log.
    init(routes: [CannedRoute]) {
        state = Mutex(State(routes: routes))
    }

    /// Adds a route after the others.
    func add(_ route: CannedRoute) {
        state.withLock { $0.routes.append(route) }
    }

    /// The log.
    var requests: [CannedRequest] {
        state.withLock { $0.log }
    }

    /// The stray requests, as `METHOD path`.
    var strays: [String] {
        state.withLock { $0.strays }
    }

    /// Sets the authority requests must name, once the port is bound; until then every request is misdirected,
    /// since no client of the test knows the port yet.
    func serve(authority: String) {
        state.withLock { $0.authority = authority }
    }

    /// Logs `request` and returns the answer of the first route that answers it, or answers a stray request (for
    /// another authority, or carrying a Fetch-metadata header) without logging it.
    func answer(_ request: CannedRequest) -> CannedResponse {
        state.withLock { state in
            guard let authority = state.authority, request.headers["host"] == authority,
                !request.headers.keys.contains(where: { $0.hasPrefix("sec-fetch-") })
            else {
                state.strays.append("\(request.method) \(request.path)")
                return .misdirected
            }
            state.log.append(request)
            return state.routes.first { $0.answers(request) }?.response ?? .unrouted
        }
    }

    /// Remembers an open connection, so `closeConnections` can end it; false once the upstream stopped.
    func open(_ exchange: CannedExchange) -> Bool {
        state.withLock { state in
            guard !state.stopped else {
                return false
            }
            state.connections[ObjectIdentifier(exchange)] = exchange
            return true
        }
    }

    /// Forgets a connection that ended.
    func closed(_ exchange: CannedExchange) {
        _ = state.withLock { $0.connections.removeValue(forKey: ObjectIdentifier(exchange)) }
    }

    /// Ends every open connection and refuses later ones.
    func closeConnections() {
        let open = state.withLock { state in
            state.stopped = true
            defer { state.connections.removeAll() }
            return Array(state.connections.values)
        }
        for exchange in open {
            exchange.cancel()
        }
    }

    /// The mutable parts.
    private struct State {
        /// The routes, in order.
        var routes: [CannedRoute]
        /// The test's own requests.
        var log: [CannedRequest] = []
        /// The stray requests, as `METHOD path`.
        var strays: [String] = []
        /// The `Host` a request must carry to be logged and routed, `127.0.0.1:<port>`; `nil` until the port is bound.
        var authority: String?
        /// The open connections.
        var connections: [ObjectIdentifier: CannedExchange] = [:]
        /// Whether the upstream stopped.
        var stopped = false
    }
}

/// One connection: it reads one request, answers it and closes.
private final class CannedExchange: Sendable {
    /// The connection.
    private let connection: NWConnection
    /// Where the request is logged and its answer found.
    private let ledger: CannedLedger
    /// The bytes received so far.
    private let received = Mutex<[UInt8]>([])

    /// An exchange on `connection`.
    init(connection: NWConnection, ledger: CannedLedger) {
        self.connection = connection
        self.ledger = ledger
    }

    /// Starts the connection on `queue` and reads the request.
    func start(on queue: DispatchQueue) {
        guard ledger.open(self) else {
            connection.cancel()
            return
        }
        connection.start(queue: queue)
        receive()
    }

    /// Ends the connection.
    func cancel() {
        connection.cancel()
    }

    /// Reads more bytes until the request is complete, then answers it.
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            let bytes = self.received.withLock { received in
                if let data {
                    received.append(contentsOf: data)
                }
                return received
            }
            switch CannedParser.parse(bytes) {
            case .complete(let request):
                self.respond(to: request)
            case .malformed:
                self.respond(with: CannedResponse.json(["errcode": "M_BAD_JSON", "error": "malformed request"], status: 400))
            case .incomplete where isComplete || error != nil:
                self.finish()
            case .incomplete:
                self.receive()
            }
        }
    }

    /// Logs `request` and sends its answer.
    private func respond(to request: CannedRequest) {
        respond(with: ledger.answer(request))
    }

    /// Sends `response` as the connection's last message and closes it once sent.
    private func respond(with response: CannedResponse) {
        connection.send(
            content: Data(response.wire), contentContext: .finalMessage, isComplete: true,
            completion: .contentProcessed { _ in self.finish() })
    }

    /// Closes the connection and forgets it.
    private func finish() {
        connection.cancel()
        ledger.closed(self)
    }
}

/// Splits received bytes into one HTTP/1.1 request with a `Content-Length` body.
private enum CannedParser {
    /// What the bytes hold.
    enum Parse {
        /// A whole request.
        case complete(CannedRequest)
        /// Not all of it yet.
        case incomplete
        /// Not a request this upstream reads.
        case malformed
    }

    /// The end of the head.
    private static let headEnd: [UInt8] = Array("\r\n\r\n".utf8)

    /// Parses `bytes`.
    static func parse(_ bytes: [UInt8]) -> Parse {
        guard let end = firstRange(of: headEnd, in: bytes) else {
            return .incomplete
        }
        let head = String(decoding: bytes[..<end], as: UTF8.self)
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first?.split(separator: " "), requestLine.count == 3 else {
            return .malformed
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else {
                return .malformed
            }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else {
            return .malformed
        }
        let length = headers["content-length"].flatMap { Int($0) } ?? 0
        let bodyStart = end &+ headEnd.count
        guard length >= 0, bytes.count &- bodyStart >= length else {
            return .incomplete
        }
        let target = String(requestLine[1])
        let components = URLComponents(string: "http://upstream" + target)
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return .complete(
            CannedRequest(
                method: String(requestLine[0]), path: path, query: query, headers: headers,
                body: Array(bytes[bodyStart..<(bodyStart &+ length)])))
    }

    /// The offset of the first occurrence of `needle` in `haystack`.
    private static func firstRange(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else {
            return nil
        }
        for start in 0...(haystack.count &- needle.count) where haystack[start..<(start &+ needle.count)].elementsEqual(needle) {
            return start
        }
        return nil
    }
}

/// A request as a local process outside the test sends it to a loopback port: raw HTTP/1.1 naming the `Host` its
/// sender picks, with the headers it adds. Some local processes probe every new loopback port (Node's `fetch` of
/// `GET /` for `localhost:<port>`, with `Sec-Fetch-Mode: cors`); the harness's self-tests send this to prove that
/// their listeners keep such a request out of what a test counts, which URLSession cannot show because it always
/// names the URL's own host.
///
/// It ends only on events: the other side closing after its answer, or the connection failing, waiting or closing
/// first. No deadline gives up on it, so an answer that comes late under load still arrives, and one that never comes
/// is a hang the runner's watchdog reports with this wait (`PendingWaits`). A connect that waits is restarted only when
/// it found its source address pair still in use before anything was sent (`WaitingConnect`); any other wait, such as
/// the one a refused connect reports, ends the stray without an answer.
package enum StrayRequest {
    /// The headers Node's `fetch` adds to a probe, as one reached a test's listener.
    package static let nodeFetch = ["User-Agent": "node", "Sec-Fetch-Mode": "cors", "Accept": "*/*", "Accept-Language": "*"]

    /// Sends `GET path` with `Host: authority` and `headers` to the loopback port of `url` on a connection of its own,
    /// and returns once the other side closed it. With `sourcePort` the connection leaves from that port of
    /// `127.0.0.1`, so a test that holds the port makes the connect wait. Before each restart `WaitingConnect` asks
    /// for, `restarting` gets the connect's error and returns whether to go on: `false` ends the stray without an
    /// answer, so a test that sees a restart it does not expect stops the stray instead of letting it repeat.
    package static func send(
        path: String, authority: String, headers: [String: String] = [:], from sourcePort: UInt16? = nil, to url: URL,
        restarting: @escaping @Sendable (NWError) -> Bool = { _ in true }
    ) async -> StrayOutcome {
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
        let fields = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = "GET \(path) HTTP/1.1\r\nHost: \(authority)\r\n\(fields)Connection: close\r\n\r\n"
        let queue = DispatchQueue(label: "fabric.stray-request")
        return await PendingWaits.shared.awaiting("127.0.0.1:\(port.rawValue) to answer the stray GET \(path)") {
            await withCheckedContinuation { (continuation: CheckedContinuation<StrayOutcome, Never>) in
                let exchange = StrayExchange(connection: connection, continuation: continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        exchange.send(Array(head.utf8))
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

/// How a `StrayRequest` ended.
package enum StrayOutcome: Sendable, Equatable {
    /// The other side answered with this status.
    case answered(status: Int)
    /// The connection was refused, failed or closed before a status line arrived.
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

/// What a raw loopback client of the harness (`StrayRequest`, the integration tests' `RawUpload`) does when its
/// connection reports `.waiting`.
///
/// Network.framework reports a connect that did not complete as waiting, not failed: a refused one too. A connect that
/// found its source address pair still in use (`EADDRINUSE`, which heavy loopback traffic causes now and then) ended
/// before anything was sent, so the other side never saw the request and connecting again sends it for the first
/// time. Every other wait ends the request: a refused connect (`ECONNREFUSED`, nothing listens on the port) is refused
/// again, and restarting it would loop for as long as nothing listens. A connection that already sent its request is
/// never restarted, so the other side never gets it twice.
package enum WaitingConnect: Sendable, Equatable {
    /// Connect again at once.
    case restart
    /// End the request without an answer.
    case end

    /// The step for a connection waiting with `error`, after its request went out when `sent`.
    package init(_ error: NWError, sent: Bool) {
        self = if !sent, case .posix(.EADDRINUSE) = error { .restart } else { .end }
    }
}

/// One stray request's connection: it restarts a connect that waits before the request went out with its source
/// address pair in use, sends the request, reads until the other side closes, and resumes its waiter once.
private final class StrayExchange: Sendable {
    /// The connection.
    private let connection: NWConnection
    /// The waiter until it was resumed, and the bytes received so far.
    private let state: Mutex<StrayState>

    /// An exchange on `connection` resuming `continuation`.
    init(connection: NWConnection, continuation: CheckedContinuation<StrayOutcome, Never>) {
        self.connection = connection
        state = Mutex(StrayState(continuation: continuation))
    }

    /// Sends the request's bytes, then reads the answer.
    func send(_ bytes: [UInt8]) {
        state.withLock { $0.sent = true }
        connection.send(
            content: Data(bytes),
            completion: .contentProcessed { error in
                if error == nil {
                    self.receive()
                } else {
                    self.finish()
                }
            })
    }

    /// Reads until the other side closes the connection.
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
            if let data {
                self.state.withLock { $0.received.append(contentsOf: data) }
            }
            if isComplete || error != nil {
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

    /// Closes the connection and resumes the waiter with what arrived, unless an earlier end did.
    func finish() {
        connection.cancel()
        state.withLock { state in
            state.continuation?.resume(returning: StrayOutcome(received: state.received))
            state.continuation = nil
        }
    }
}

/// The mutable part of a `StrayExchange`.
private struct StrayState {
    /// The waiter until it was resumed.
    var continuation: CheckedContinuation<StrayOutcome, Never>?
    /// Whether the request went out, after which a waiting connection ends.
    var sent = false
    /// The bytes received so far.
    var received: [UInt8] = []
}
