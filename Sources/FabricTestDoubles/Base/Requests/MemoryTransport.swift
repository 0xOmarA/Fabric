import FabricAPI
import FabricCore
import FabricJSON
package import FabricNet
package import FabricTestServer
import Foundation

/// The wire to in-process homeservers: FabricNet's real coordinator, request building, deadlines and classification
/// over `MemoryHomeserver`s, so runtime and app compositions run against a server on a manual clock with no socket
/// (docs/TESTING.md 2, "Servers"). It replaces the counting and held transports of single test targets.
///
/// Each request goes to the server of its URL's host, as the `ServerRequest` the server's other callers send: the
/// percent-encoded path, the query, the body bytes and the bearer token. What the server gives back is reported to the
/// coordinator's observer as a real exchange reports it, on the thread that answered (the test's, a route's, the
/// server clock's timer): the head, the body bytes, one completion. Built with `.direct` collection, a 2xx body of a
/// download goes to the file its plan names, from its first byte, and every other body stays in memory. Built with
/// `.urlLoading`, every answer goes through FabricNet's own response collection (`AnswerCollection`), in deliveries of
/// at most 64 KiB, so a `/sync` body above the spill threshold spills to its account's file and the census meters of
/// the composition the transport serves move as they move for URL loading (CR-W13-133); `HostRig` builds each member's
/// transport so. Cancelling the handle withdraws a parked request. A host with no server fails as a name that does not
/// resolve.
///
/// ```swift
/// let server = MemoryHomeserver(time: serverTime)
/// let transport = MemoryTransport(servers: ["example.org": server])
/// let coordinator = RequestCoordinator(configuration: CoordinatorConfiguration(
///     accounts: accounts, credentials: credentials, transport: transport, time: time.timeSource, spill: .memoryOnly))
/// ```
package final class MemoryTransport: HTTPTransport {
    /// The servers by host name.
    private let servers: [String: MemoryHomeserver]
    /// How answers reach the observer.
    private let collection: MemoryCollection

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
        server.receive(Self.serverRequest(request), ticket: ticket) { reply in
            if case .answered(let response) = reply, case .urlLoading(let loading) = collection {
                loading.report(
                    status: response.status, headers: response.headers, body: response.body, url: url, destination: destination, to: observer)
                return
            }
            Self.report(reply, destination: destination, to: observer)
        }
        return MemoryExchangeHandle(withdraw: { server.withdraw(ticket) })
    }

    /// Nothing is pooled.
    package func flushConnections() async {}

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

    /// Reports `reply` to `observer` as a URL-loading exchange ends.
    private static func report(_ reply: ServerReply, destination: BodyDestination, to observer: any TransportObserver) {
        switch reply {
        case .answered(let response):
            observer.transportReceivedHead()
            if !response.body.isEmpty {
                observer.transportReceived(byteCount: response.body.count)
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
