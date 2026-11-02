import FabricAPI
import FabricNet
import Foundation
import Synchronization

/// The production URLSession transport behind a fixed origin map: a request to a mapped origin goes to its
/// replacement instead, with path and query unchanged. This stands in for DNS and TLS in the sign-in suite:
/// `https://fabric.test` (what discovery derives from a server name) reaches the fault proxy over plain HTTP,
/// and tuwunel's own OAuth endpoints, which its metadata names by tuwunel's address, go through the proxy too,
/// so the proxy sees and can fault every request Fabric makes. Every request it starts is kept in `sent`, because the
/// proxy logs no bodies and some tests check what Fabric put on the wire.
struct RoutingTransport: HTTPTransport {
    /// The real transport.
    private let wrapped: URLSessionTransport
    /// Replacement origins by original origin (`scheme://host[:port]`).
    private let routes: [String: URL]
    /// The requests started so far.
    let sent = SentRequests()

    /// A transport that sends requests for each key of `routes` to its value.
    init(routes: [URL: URL]) {
        wrapped = URLSessionTransport(appVersion: "test")
        self.routes = Dictionary(uniqueKeysWithValues: routes.map { (Self.origin(of: $0.key), $0.value) })
    }

    /// Records `request` and starts it at its routed address.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        sent.record(request)
        return wrapped.start(rerouted(request), observer: observer)
    }

    /// Flushes the real transport.
    func flushConnections() async {
        await wrapped.flushConnections()
    }

    /// `request` with its origin replaced when the map names it.
    private func rerouted(_ request: TransportRequest) -> TransportRequest {
        guard let target = routes[Self.origin(of: request.url)],
            var components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        else {
            return request
        }
        components.scheme = target.scheme
        components.host = target.host()
        components.port = target.port
        guard let url = components.url else {
            return request
        }
        return TransportRequest(
            method: request.method, url: url, headers: request.headers, authorization: request.authorization,
            body: request.body, session: request.session, backstop: request.backstop, destination: request.destination)
    }

    /// `scheme://host[:port]` of `url`.
    private static func origin(of url: URL) -> String {
        "\(url.scheme ?? "")://\(url.host() ?? "")\(url.port.map { ":\($0)" } ?? "")"
    }
}

/// The requests a `RoutingTransport` started, in order.
final class SentRequests: Sendable {
    /// The requests so far.
    private let log = Mutex<[TransportRequest]>([])

    /// Keeps `request`.
    func record(_ request: TransportRequest) {
        log.withLock { $0.append(request) }
    }

    /// The credential each request whose path starts with `prefix` carried, oldest first, so a test can show a request
    /// went out with none.
    func authorizations(pathPrefix prefix: String) -> [RequestAuthorization] {
        log.withLock { requests in
            requests.filter { $0.url.path().hasPrefix(prefix) }.map(\.authorization)
        }
    }

    /// The bodies of the requests with `method` to `path`, oldest first; a request without bytes has an empty body.
    func bodies(_ method: FabricAPI.HTTPMethod, path: String) -> [[UInt8]] {
        log.withLock { requests in
            requests.filter { $0.method == method && $0.url.path() == path }.map { request in
                if case .bytes(let bytes) = request.body {
                    return bytes
                }
                return []
            }
        }
    }
}
