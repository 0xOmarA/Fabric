import FabricAPI
import FabricCore
import FabricJSON
package import FabricNet
package import FabricTestServer
import Foundation
internal import Synchronization

/// The wire to in-process homeservers: FabricNet's real coordinator, request building, deadlines and classification
/// over `MemoryHomeserver`s, so runtime and app compositions run against a server on a manual clock with no socket
/// (docs/TESTING.md 2, "Servers"). It replaces the counting and held transports of single test targets.
///
/// Each request goes to the server of its URL's host, as the `ServerRequest` the server's other callers send: the
/// percent-encoded path, the query, the body bytes and the bearer token. What the server gives back is reported to the
/// coordinator's observer as a real exchange reports it, on the thread that answered (the test's, a route's, the
/// server clock's timer): the head, the body bytes, one completion; a paced answer (`MemoryHomeserver.pace`) reports
/// its head and each chunk as the server clock brings them, so the coordinator's byte-aware deadlines see a slow but
/// flowing body as they see one on a real connection. Built with `.direct` collection, a 2xx body of a download goes
/// to the file its plan names, from its first byte, and every other body stays in memory. Built with `.urlLoading`,
/// every answer goes through FabricNet's own response collection (`AnswerCollection`), in deliveries of at most 64 KiB,
/// so a `/sync` body above the spill threshold spills to its account's file and the census meters of the composition
/// the transport serves move as they move for URL loading (CR-W13-133); the head and bytes a paced answer already
/// reported are not reported twice, and a body still being delivered when the exchange is cancelled stops there.
/// `HostRig` builds each member's transport so. An upload whose body the server lets
/// flow under the test's control (`MemoryHomeserver.flowBodies(of:)`) reports each move as body bytes sent, as URL
/// loading reports a body leaving. Cancelling the handle withdraws a parked request, or cuts a body still flowing. A
/// host with no server fails as a name that does not resolve.
///
/// `heldByServers` counts the requests this wire handed to a server that the server has not let go of yet (parked,
/// held, or a paced answer still flowing): from the moment the server receives one to the moment FabricNet's observer
/// has heard its reply. Both directions run on the thread that acts, so once a composition and its servers are at rest
/// the count equals the exchanges FabricNet has on the wire (`net.inFlight`); a rig compares the two at its rests and
/// fails when they differ (docs/TESTING.md 2 "Processes"; CR-W13-168). A request counts until the observer returned,
/// and the observer counts the waiting caller busy before it lets the exchange go (`TrackedResumer.claim`), so even
/// while an answer is being handed back on another task, a sender that reads quiet never has more exchanges on the
/// wire than this count: a member's own rest, which other tasks may run beside, can compare the two that way.
///
/// ```swift
/// let server = MemoryHomeserver(time: serverTime)
/// let transport = MemoryTransport(servers: ["example.org": server])
/// let coordinator = RequestCoordinator(configuration: CoordinatorConfiguration(
///     accounts: accounts, credentials: credentials, transport: transport, time: time.timeSource, spill: .memoryOnly))
/// #expect(transport.heldByServers == coordinator.exchangesInFlight)   // at rest
/// ```
package final class MemoryTransport: HTTPTransport {
    /// The servers by host name.
    private let servers: [String: MemoryHomeserver]
    /// How answers reach the observer.
    private let collection: MemoryCollection
    /// The requests a server received and has not answered back yet.
    private let held = HeldByServers()

    /// A wire to `servers`, keyed by the host of the URLs that reach each, reporting answers as `collection` says.
    package init(servers: [String: MemoryHomeserver], collection: MemoryCollection = .direct) {
        self.servers = servers
        self.collection = collection
    }

    /// Hands the request to its host's server and reports the reply to `observer`; the handle withdraws it.
    package func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        guard let host = request.url.host(percentEncoded: false), let server = servers[host] else {
            observer.transportFinished(.failed(.cannotFindHost, .notStarted))
            return MemoryExchangeHandle(withdraw: {})
        }
        let ticket = server.issueTicket()
        let destination = request.destination
        let collection = collection
        let url = request.url
        let streamed = StreamedParts()
        let cut = Mutex(false)
        let held = held
        // Counted before the server sees it, so a reply on arrival (inside `receive`) never takes the count below zero.
        held.received()
        server.receive(
            Self.serverRequest(request), ticket: ticket, sent: { total in observer.transportSent(totalBytes: total) },
            progress: { part in
                switch part {
                case .head:
                    streamed.headArrived()
                    observer.transportReceivedHead()
                case .bytes(let count):
                    streamed.add(count)
                    observer.transportReceived(byteCount: count)
                }
            },
            reply: { reply in
                // Let go of only once the observer heard the reply: it counts the waiting caller busy first, so a sender
                // that reads quiet never has an exchange on the wire this count has already let go of.
                defer { held.answered() }
                if case .answered(let response) = reply, case .urlLoading(let loading) = collection {
                    loading.report(
                        status: response.status, headers: response.headers, body: response.body, url: url, destination: destination,
                        to: UnstreamedRemainder(observer: observer, streamed: streamed.reading), cancelled: { cut.withLock { $0 } || observer.cancelling })
                    return
                }
                Self.report(reply, destination: destination, streamed: streamed, to: observer)
            })
        return MemoryExchangeHandle(withdraw: {
            cut.withLock { $0 = true }
            server.withdraw(ticket)
        })
    }

    /// Nothing is pooled.
    package func flushConnections() async {}

    /// The requests this wire handed to a server whose reply FabricNet's observer has not heard yet: parked, held by a
    /// test, or a paced answer whose body is still flowing. A rig's whole rest requires it to equal the sender's
    /// `net.inFlight`; a member's own rest, that the sender's `net.inFlight` is not above it.
    package var heldByServers: Int {
        held.count
    }

    /// The request as the server reads it.
    private static func serverRequest(_ request: TransportRequest) -> ServerRequest {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: ServerRequestBody =
            switch request.body {
            case .none: .empty
            case .bytes(let bytes): .bytes(bytes)
            case .file(let staged): .file(staged)
            }
        let caller: ServerCaller =
            switch request.authorization {
            case .bearer(let token): .bearer(token)
            case .identityBearer, .none: .anonymous
            }
        return ServerRequest(
            request.method, request.url.path(percentEncoded: true),
            query: items.map { QueryItem(name: $0.name, value: $0.value ?? "") }, body: body, caller: caller)
    }

    /// Reports `reply` to `observer` as a URL-loading exchange ends: the head and the body bytes a paced answer did not
    /// report as they flowed (`streamed`), then the completion.
    private static func report(_ reply: ServerReply, destination: BodyDestination, streamed: StreamedParts, to observer: any TransportObserver) {
        switch reply {
        case .answered(let response):
            let already = streamed.reading
            if !already.head {
                observer.transportReceivedHead()
            }
            if response.body.count > already.bytes {
                observer.transportReceived(byteCount: response.body.count - already.bytes)
            }
            observer.transportFinished(completion(of: response, destination: destination))
        case .failed(.notConnected):
            observer.transportFinished(.failed(.notConnectedToInternet, .notStarted))
        case .failed(.connectionLost):
            observer.transportFinished(.failed(.networkConnectionLost, .started))
        case .failed(.timedOut):
            observer.transportFinished(.failed(.timedOut, .started))
        case .refused(.cancelled):
            observer.transportFinished(.cancelled(.started))
        case .refused(.callerDead):
            observer.transportFinished(.cancelled(.notStarted))
        }
    }

    /// The completion of an answer: a download's 2xx body written to its file, every other body in memory.
    private static func completion(of response: DeliveredAnswer, destination: BodyDestination) -> TransportCompletion {
        guard case .file(let plan) = destination else {
            return .response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body)))
        }
        plan.head.record(ResponseHead(status: response.status, headers: response.headers))
        guard (200..<300).contains(response.status) else {
            return .response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body)))
        }
        do {
            try Data(response.body).write(to: plan.url)
            return .response(
                TransportResponse(status: response.status, headers: response.headers, body: .source(try FileByteSource(url: plan.url))))
        } catch {
            return .failed(.destinationUnwritable, .started)
        }
    }
}

/// The requests a `MemoryTransport`'s servers received whose reply FabricNet has not heard yet (`heldByServers`): one
/// more when a request is handed to its server, one fewer once the observer heard the server's reply, whatever thread
/// does it.
private final class HeldByServers: Sendable {
    /// The count.
    private let state = Mutex(0)

    /// Nothing held.
    init() {}

    /// A server is about to receive a request.
    func received() {
        state.withLock { $0 += 1 }
    }

    /// FabricNet's observer heard the reply to a request.
    func answered() {
        state.withLock { $0 -= 1 }
    }

    /// The requests held now.
    var count: Int {
        state.withLock { $0 }
    }
}

/// What a paced answer reported before it completed: whether its head came, and how many body bytes.
private final class StreamedParts: Sendable {
    /// The head flag and the byte count.
    private let state = Mutex(StreamedReading(head: false, bytes: 0))

    /// The head came.
    func headArrived() {
        state.withLock { $0.head = true }
    }

    /// `count` more body bytes came.
    func add(_ count: Int) {
        state.withLock { $0.bytes += count }
    }

    /// What came so far.
    var reading: StreamedReading {
        state.withLock { $0 }
    }
}

/// The parts of an answer reported so far.
private struct StreamedReading: Sendable {
    /// Whether the head was reported.
    var head: Bool
    /// Body bytes reported.
    var bytes: Int
}

/// The observer of a collected answer (`MemoryCollection.urlLoading`) that passes on only what a paced answer did not
/// already report as it flowed: the head once, and the body bytes past those `streamed` counted, so the coordinator
/// sees each part of the answer exactly once.
private final class UnstreamedRemainder: TransportObserver {
    /// The exchange's own observer.
    private let observer: any TransportObserver
    /// Whether the head is still to be passed on, and how many collected bytes are still to be skipped.
    private let pending: Mutex<StreamedReading>

    /// A filter in front of `observer` for an answer of which `streamed` was already reported.
    init(observer: any TransportObserver, streamed: StreamedReading) {
        self.observer = observer
        pending = Mutex(streamed)
    }

    /// Passes the head on unless the paced answer reported it.
    func transportReceivedHead() {
        let reported = pending.withLock { reading in
            let reported = reading.head
            reading.head = true
            return reported
        }
        if !reported {
            observer.transportReceivedHead()
        }
    }

    /// Passes on the bytes of this delivery that the paced answer did not report.
    func transportReceived(byteCount: Int) {
        let fresh = pending.withLock { reading in
            let skipped = min(reading.bytes, byteCount)
            reading.bytes = reading.bytes &- skipped
            return byteCount &- skipped
        }
        if fresh > 0 {
            observer.transportReceived(byteCount: fresh)
        }
    }

    /// Passes the upload progress on.
    func transportSent(totalBytes: Int64) {
        observer.transportSent(totalBytes: totalBytes)
    }

    /// Passes the completion on.
    func transportFinished(_ completion: TransportCompletion) {
        observer.transportFinished(completion)
    }

    /// Whether the exchange's own observer is being cancelled.
    var cancelling: Bool {
        observer.cancelling
    }
}

/// Withdraws one exchange's request from its server; harmless once the request was answered.
private struct MemoryExchangeHandle: TransportHandle {
    /// Withdraws the request.
    let withdraw: @Sendable () -> Void

    /// Withdraws the request.
    func cancel() {
        withdraw()
    }
}

/// How a `MemoryTransport` reports an answer to its observer.
package enum MemoryCollection: Sendable {
    /// Whole, from memory: the head, one delivery of the body and the completion; a 2xx download body is written to its
    /// plan's file at once.
    case direct
    /// As URL loading collects it (`AnswerCollection`): bodies spill above the threshold and the census meters move.
    case urlLoading(AnswerCollection)
}
