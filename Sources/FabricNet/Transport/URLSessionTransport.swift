import FabricAPI
package import FabricCore
package import Foundation
internal import Synchronization

/// The production wire: the two `URLSession`s of a process (ES 1.3.3), created once and shared by every
/// account.
///
/// `api` carries sync, sends, pagination, fetches, keys, maintenance and authentication; `transfer` carries
/// media and is created only when the first transfer starts (the agent creates it only to resume an upload
/// it inherited), so a 2 GB transfer never shares a connection with `/sync`. Neither session caches,
/// stores cookies or credentials, or waits for connectivity on its own: the coordinator gates connectivity
/// and times every request itself, and the per-request `timeoutInterval` is only a backstop, absent under a manual
/// clock (`TransportBackstop`). URLSession's task and delegate callbacks are the outside world to the tracked tasks:
/// a caller waits for them through `Exchange.outcome`'s external wait (backbone 3.7), so this file is on lint L23's
/// allowlist.
package final class URLSessionTransport: HTTPTransport {
    /// The API session and its delegate.
    private let api: SessionPair
    /// The transfer session, once created.
    private let transfer = Mutex<SessionPair?>(nil)
    /// The `User-Agent` both sessions send.
    private let userAgent: String
    /// The meters each response collector counts the body bytes it holds and the body files it has open in (backbone
    /// 6.4), taken from the census when the transport is built.
    private let meters: CollectorMeters
    /// Which certificate authorities both sessions trust: the system's in every production process.
    private let trust: ServerTrust

    /// A transport whose sessions identify as `Fabric/<version> (macOS <version>)`, counting in `census`, where its
    /// `net.responseBody` and `files.open` meters are made now, so they show at zero before the first request, and
    /// trusting servers' certificates as `trust` says (the system's settings alone unless a test copy was given an
    /// authority of its own, `ServerTrust`).
    package init(appVersion: String, census: ResourceCensus = .standalone(), trust: ServerTrust = .system) {
        meters = CollectorMeters(in: census)
        self.trust = trust
        let system = ProcessInfo.processInfo.operatingSystemVersion
        userAgent = "Fabric/\(appVersion) (macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion))"
        api = SessionPair(configuration: Self.configuration(maximumConnections: 6, userAgent: userAgent), trust: trust)
    }

    /// A session retains its delegate until it is invalidated, so the transport that owns the sessions ends
    /// them when it goes away (Law 20): running tasks finish, nothing new starts.
    deinit {
        api.session.finishTasksAndInvalidate()
        transfer.withLock { $0 }?.session.finishTasksAndInvalidate()
    }

    /// Starts `request` on its session.
    package func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        let pair = session(for: request.session)
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        switch request.backstop {
        case .after(let backstop): urlRequest.timeoutInterval = backstop.secondsValue
        case .none: urlRequest.timeoutInterval = Self.resourceLimit.secondsValue
        }
        request.headers.forEach { urlRequest.setValue($0.value, forHTTPHeaderField: $0.name) }
        AuthorizationHeader.apply(request.authorization, to: &urlRequest)
        let task: URLSessionTask
        switch request.body {
        case .none:
            task = pair.session.dataTask(with: urlRequest)
        case .bytes(let bytes):
            task = pair.session.uploadTask(with: urlRequest, from: Data(bytes))
        case .file(let file):
            urlRequest.setValue(String(file.byteCount), forHTTPHeaderField: "Content-Length")
            task = pair.session.uploadTask(with: urlRequest, fromFile: file.url)
        }
        pair.delegate.register(ResponseCollector(observer: observer, destination: request.destination, meters: meters), for: task)
        task.resume()
        return URLTaskHandle(task: task)
    }

    /// Flushes both sessions so new requests open new connections. Each flush's completion comes from URLSession, so
    /// the wait for it is an external wait (backbone 3.7) on `net.flush`.
    package func flushConnections() async {
        let pairs = [api] + (transfer.withLock { $0 }.map { [$0] } ?? [])
        for pair in pairs {
            await ExternalWait.wait(on: "net.flush") { (resumer: TrackedResumer<Void, Never>) in
                pair.session.flush { resumer.resume(returning: ()) }
            }
        }
    }

    /// The session of `kind`, creating the transfer session on first use.
    private func session(for kind: SessionKind) -> SessionPair {
        switch kind {
        case .api:
            return api
        case .transfer:
            return transfer.withLock { transfer in
                if let existing = transfer {
                    return existing
                }
                let configuration = Self.configuration(maximumConnections: RateClassGate.transferConnections, userAgent: userAgent)
                let created = SessionPair(configuration: configuration, trust: trust)
                transfer = created
                return created
            }
        }
    }

    /// The `Accept-Language` of every request: any language, so no request carries the user's (C105).
    static let acceptLanguage = "*"

    /// The session's limit on one task's whole life (ES 1.3.3): no total deadline in practice. A request without a
    /// backstop (`TransportBackstop.none`) gets it as its idle interval too, since URLSession has no "no limit".
    private static let resourceLimit: Duration = .seconds(7 * 24 * 3_600)

    /// The configuration of ES 1.3.3: ephemeral, no cache, cookies or credential storage, no implicit waiting,
    /// TLS 1.2 or later, a 7-day resource limit (no total deadline), system proxies untouched, and `Accept-Language: *`:
    /// left unset, URLSession sends the user's preferred languages (`tr-TR,tr;q=0.9` on a Mac set to Turkish), so every
    /// request's bytes would depend on the Mac's language (BB-A18, C105).
    private static func configuration(maximumConnections: Int, userAgent: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = maximumConnections
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.timeoutIntervalForResource = resourceLimit.secondsValue
        configuration.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Language": acceptLanguage]
        return configuration
    }
}

/// A session with its delegate.
private struct SessionPair: Sendable {
    /// The session.
    let session: URLSession
    /// Its delegate, which routes callbacks to collectors.
    let delegate: SessionDelegate

    /// A session over `configuration` with a fresh delegate trusting as `trust` says.
    init(configuration: URLSessionConfiguration, trust: ServerTrust) {
        let delegate = SessionDelegate(trust: trust)
        self.delegate = delegate
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}

/// Cancels a URLSession task.
private struct URLTaskHandle: TransportHandle {
    /// The task.
    let task: URLSessionTask

    /// Cancels the task; URLSession then completes it with `cancelled`.
    func cancel() {
        task.cancel()
    }

    /// The body bytes the task has written, as URL loading counts them (`countOfBytesSent`).
    var bodyBytesWritten: Int64? {
        task.countOfBytesSent
    }
}

/// Routes a session's callbacks to the collector of each task.
///
/// It adopts `URLSessionTaskDelegate` and answers the two data-task callbacks by their Objective-C selectors, so the
/// body arrives as the `NSData` URLSession delivers: a dispatch data object whose regions are the network buffers it
/// read since the last callback, which may be discontiguous (Foundation's own note on `didReceiveData`). The Swift
/// requirement of `URLSessionDataDelegate` takes `Data`, and bridging a discontiguous delivery to `Data` copies it into
/// one contiguous block as large as the delivery: at local speeds several megabytes per callback, each a block of a
/// new size that the allocator keeps after it is freed, which held the agent's footprint over its budget while a
/// catch-up response arrived (backbone 2.1, 9.1; BB-A22). Each region now reaches the collector as a `Data` sharing
/// its bytes (`NSData.regions`).
final class SessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    /// Collectors by task identifier.
    private let collectors = Mutex<[Int: ResponseCollector]>([:])
    /// Which certificate authorities the session trusts.
    private let trust: ServerTrust

    /// A delegate trusting servers' certificates as `trust` says.
    init(trust: ServerTrust = .system) {
        self.trust = trust
    }

    /// A server trust challenge: the system's default handling, the same as a delegate that answers no challenge,
    /// unless a test copy's trust names an authority for a loopback server (`ServerTrust.answer`). Every other challenge
    /// gets the default handling too.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let presented = space.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        switch trust.answer(host: space.host, presented: presented) {
        case .systemDecides: completionHandler(.performDefaultHandling, nil)
        case .trusted(let evaluated): completionHandler(.useCredential, URLCredential(trust: evaluated))
        }
    }

    /// Registers the collector of `task` before it is resumed.
    func register(_ collector: ResponseCollector, for task: URLSessionTask) {
        collectors.withLock { $0[task.taskIdentifier] = collector }
    }

    /// The head (`URLSessionDataDelegate`'s `urlSession(_:dataTask:didReceive:completionHandler:)`): allowed,
    /// reported.
    @objc(URLSession:dataTask:didReceiveResponse:completionHandler:)
    func receivedHead(
        _ session: URLSession, dataTask: URLSessionDataTask, response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            collector(of: dataTask)?.received(head: http)
        }
        completionHandler(.allow)
    }

    /// Body bytes (`URLSessionDataDelegate`'s `urlSession(_:dataTask:didReceive:)`), handed on region by region
    /// without a copy.
    @objc(URLSession:dataTask:didReceiveData:)
    func receivedBody(_ session: URLSession, dataTask: URLSessionDataTask, bytes: NSData) {
        collector(of: dataTask)?.received(data: bytes)
    }

    /// Upload progress.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        collector(of: task)?.sent(totalBytes: totalBytesSent)
    }

    /// A redirect hop within the request's origin carries the original request's `Authorization`; a hop to another
    /// origin (scheme, host or port, the scheme's default port filled in) goes without it, and so does every hop after
    /// it, even one back to the original origin. URLSession itself offers every hop without `Authorization`, so the
    /// header is put back from the original request for a same-origin hop rather than kept. The collector records the
    /// removal, so a 401 or 403 from a server that never saw the token cannot end the session (ES 1.3.3, 1.3.4).
    /// Authenticated media may be redirected with 307 or 308 at the server's choice, typically to a content delivery
    /// network (`authed-content-repo.yaml`).
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let authorization = task.originalRequest?.value(forHTTPHeaderField: "Authorization") else {
            completionHandler(request)
            return
        }
        let collector = collector(of: task)
        var next = request
        if URLOrigin.same(task.originalRequest?.url, request.url), collector?.credentials != .withheldOnRedirect {
            next.setValue(authorization, forHTTPHeaderField: "Authorization")
        } else {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
            collector?.withheldCredentials()
        }
        completionHandler(next)
    }

    /// Whether the request started, from the metrics (E10); delivered before completion.
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let started = metrics.transactionMetrics.contains { $0.requestStartDate != nil }
        collector(of: task)?.recorded(start: started ? .started : .notStarted)
    }

    /// Completion: the collector reports and is forgotten.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let collector = collectors.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        collector?.finished(error: error)
    }

    /// The collector of a task.
    private func collector(of task: URLSessionTask) -> ResponseCollector? {
        collectors.withLock { $0[task.taskIdentifier] }
    }
}

/// The origin of a URL (RFC 6454): lowercased scheme and host, and the port with the scheme's default filled in,
/// so `https://h/` and `https://h:443/` are one origin and a same-origin redirect keeps its token.
struct URLOrigin: Hashable {
    /// The lowercased scheme.
    let scheme: String
    /// The lowercased host.
    let host: String
    /// The explicit port, else the scheme's default.
    let port: Int

    /// The origin of `url`; `nil` without a scheme or host, or without a port for a scheme with no default.
    init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false)?.lowercased(),
            let port = url.port ?? Self.defaultPort(of: scheme)
        else {
            return nil
        }
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    /// Whether `first` and `second` share an origin; a URL without one shares none.
    static func same(_ first: URL?, _ second: URL?) -> Bool {
        guard let first = first.flatMap(URLOrigin.init), let second = second.flatMap(URLOrigin.init) else {
            return false
        }
        return first == second
    }

    /// The default port of `scheme` (RFC 9110 sections 4.2.1, 4.2.2).
    private static func defaultPort(of scheme: String) -> Int? {
        switch scheme {
        case "http": 80
        case "https": 443
        default: nil
        }
    }
}

/// Seconds as `TimeInterval` for Foundation APIs.
extension Duration {
    /// The duration in seconds.
    var secondsValue: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
