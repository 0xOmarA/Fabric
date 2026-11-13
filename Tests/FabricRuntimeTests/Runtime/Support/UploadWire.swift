import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestServer
import FabricTestTime
import Foundation

/// The production runtime's uploads over FabricNet's real coordinator to one `MemoryHomeserver`, as `MemoryTransport`
/// of FabricTestDoubles carries them for other compositions (this target links only the server): a request goes to the
/// server whatever host it names, a body the server lets flow under the test's control (`flowBodies(of:)`) reports each
/// move as body bytes sent, as URL loading reports a body leaving, and the coordinator's cancel of the exchange is the
/// request closed: a body still flowing is cut and never reaches the server, a request the server parked is withdrawn.
///
/// ```swift
/// let wire = UploadWire(server: server)
/// let transfers = wire.coordinator(time: time.timeSource)
/// ```
final class UploadWire: HTTPTransport {
    /// The server.
    private let server: MemoryHomeserver

    /// A wire to `server`.
    init(server: MemoryHomeserver) {
        self.server = server
    }

    /// FabricNet's coordinator over the wire for every account, with a token that never changes, on `time`.
    func coordinator(time: TimeSource) throws -> RequestCoordinator {
        RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: try HomeserverURL(validating: "https://fabric.test")), credentials: FixedToken(),
                transport: self, time: time, spill: .memoryOnly))
    }

    /// Hands the request to the server and reports what comes back to `observer`; the handle withdraws it.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        let ticket = server.issueTicket()
        let destination = request.destination
        server.receive(
            Self.serverRequest(request), ticket: ticket, sent: { total in observer.transportSent(totalBytes: total) }, progress: nil,
            reply: { reply in Self.report(reply, destination: destination, to: observer) })
        let server = server
        return WireHandle(withdraw: { server.withdraw(ticket) })
    }

    /// Nothing is pooled.
    func flushConnections() async {}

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

    /// Reports `reply` as a URL-loading exchange ends; a download's 2xx body is written to its file.
    private static func report(_ reply: ServerReply, destination: BodyDestination, to observer: any TransportObserver) {
        switch reply {
        case .answered(let response):
            observer.transportReceivedHead()
            if !response.body.isEmpty {
                observer.transportReceived(byteCount: response.body.count)
            }
            guard case .file(let plan) = destination, (200..<300).contains(response.status) else {
                observer.transportFinished(.response(TransportResponse(status: response.status, headers: response.headers, body: .memory(response.body))))
                return
            }
            plan.head.record(ResponseHead(status: response.status, headers: response.headers))
            do {
                try Data(response.body).write(to: plan.url)
                observer.transportFinished(
                    .response(TransportResponse(status: response.status, headers: response.headers, body: .source(try FileByteSource(url: plan.url)))))
            } catch {
                observer.transportFinished(.failed(.destinationUnwritable, .started))
            }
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
}

/// Withdraws one exchange's request from the server; harmless once it was answered.
private struct WireHandle: TransportHandle {
    /// Withdraws the request.
    let withdraw: @Sendable () -> Void

    /// Withdraws the request.
    func cancel() {
        withdraw()
    }
}

/// Every account at one homeserver.
private struct AnyAccountAt: AccountEndpoints {
    /// The homeserver.
    let homeserver: HomeserverURL

    /// The homeserver, whichever account asks.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        .found(homeserver)
    }
}

/// A token that never changes.
private struct FixedToken: CredentialSource {
    /// The token at the initial generation.
    func current(for account: AccountKey) async -> CredentialRead {
        .token(AccessToken("upload-wire-token"), .initial, .member)
    }

    /// Never refreshed.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .softLoggedOut
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }
}
