internal import FabricJSON
package import Foundation
internal import Synchronization

/// The fault proxy process: one `Tests/Peers/proxy/fault_proxy.py` serving many listeners (ES 1.13.3).
///
/// Every test that needs a proxy opens a listener on a host (`open(upstream:clock:port:logLimit:owner:)`): a port of
/// its own in front of its own upstream, with its own rules, profiles, counters, request log, guest rules and clock.
/// A listener costs one command, where a proxy of its own cost a Python launch, and the spec index and guest list the
/// proxy reads are parsed once per process. The test process normally shares one host (`shared()`); a test that must
/// see the proxy process itself end (a run that proves it stopped every process it started) launches one of its own.
///
/// The host exits when its standard input closes, so it ends with the test process; `stop()` ends it earlier and
/// cancels every request its listeners still handle, so nothing waits for a shutdown grace.
///
/// ```swift
/// let proxy = try await ProxyHost.shared().open(upstream: tenant.serverURL, clock: .virtual)
/// ```
package final class ProxyHost: Sendable {
    /// The loopback ports where the proxy owns upstream write admission.
    private static let routes = Mutex<[Int: Route]>([:])

    /// The JSON-line connection to the process.
    private let peer: JSONLinePeer

    /// A host speaking to the launched process `peer`.
    private init(peer: JSONLinePeer) {
        self.peer = peer
    }

    /// The process identifier of the proxy process, for a run that checks it stopped every process it started.
    package var processIdentifier: Int32 {
        peer.process.processIdentifier
    }

    /// How the process ended; `nil` while it runs.
    package var exit: ProcessExit? {
        peer.process.exit
    }

    /// Launches a host of its own and returns once it is ready to open listeners.
    package static func launch() async throws(HarnessFailure) -> ProxyHost {
        let environment = HarnessEnvironment.current
        let peer = try await PythonPeer.launch(
            name: "fault-proxy", script: "proxy/fault_proxy.py", arguments: ["--spec-dir", environment.specDirectory.path()])
        do throws(HarnessFailure) {
            _ = try await peer.waitForEvent(named: "ready")
        } catch {
            await peer.stop()
            throw error
        }
        return ProxyHost(peer: peer)
    }

    /// The host this test process shares, launched by its first caller (every caller meanwhile waits for that one
    /// launch); a host that died is replaced by the next caller.
    package static func shared() async throws(HarnessFailure) -> ProxyHost {
        try await SharedProxyHost.instance.host()
    }

    /// Opens a listener in front of `upstream` whose delays wait on `clock`, whose log holds the last `logLimit`
    /// requests and whose `/sync` long polls end as `longPoll` says, on `port` (an ephemeral port when `nil`, the only
    /// reason a caller gives one being an address a server must advertise before the listener exists). A listener
    /// `owner`ed by a tenant refuses other tenants' tokens.
    package func open(
        upstream: URL, clock: ProxyClock, port: UInt16? = nil, logLimit: Int = FaultProxy.defaultLogLimit,
        owner: ListenerOwner = .unowned, longPoll: LongPollMode = .upstream
    ) async throws(HarnessFailure) -> FaultProxy {
        var arguments: JSONObject = [
            "upstream": .string(upstream.absoluteString), "clock": .string(clock.rawValue),
            "log_limit": .number(JSONNumber(logLimit)),
        ]
        if let port {
            arguments["port"] = .number(JSONNumber(Int(port)))
        }
        switch longPoll {
        case .upstream:
            arguments["long_poll"] = "upstream"
        case .virtual:
            arguments["long_poll"] = "virtual"
        case .realLongPoll(let reason):
            arguments["long_poll"] = "real"
            arguments["long_poll_reason"] = .string(reason)
        }
        switch owner {
        case .unowned:
            break
        case .tenant(let tag, let tokens):
            arguments["tenant"] = .string(tag)
            arguments["tokens"] = .array(tokens.map { .string($0) })
        }
        let result = try await peer.send("open_listener", .object(arguments))
        let opened = try Self.decoded("open_listener result") { () throws(JSONDecodingError) -> OpenedListener in
            OpenedListener(
                listener: try result.decode(Int.self, at: "listener"), port: try result.decode(Int.self, at: "port"),
                clock: try result.decode(String.self, at: "clock"))
        }
        guard let url = URL(string: "http://127.0.0.1:\(opened.port)") else {
            throw .malformed(what: "open_listener result", reason: "port \(opened.port) does not form a URL")
        }
        /* The handle carries the clock the listener reports, not the one asked for, so a proxy that opened another
           clock than requested shows in `FaultProxy.clock`. */
        guard let reported = ProxyClock(rawValue: opened.clock) else {
            throw .malformed(what: "open_listener result", reason: "unknown clock \(opened.clock)")
        }
        let listener = ProxyListenerID(rawValue: opened.listener)
        Self.routes.withLock { $0[opened.port] = Route(host: self, listener: listener) }
        return FaultProxy(url: url, clock: reported, host: self, listener: listener)
    }

    /// Whether this address is an open proxy listener, whose client wait is separate from its upstream request.
    static func serves(_ url: URL) -> Bool {
        guard url.scheme == "http", url.host() == "127.0.0.1", let port = url.port else {
            return false
        }
        return routes.withLock { routes in
            guard let host = routes[port]?.host, host.exit == nil else {
                routes.removeValue(forKey: port)
                return false
            }
            return true
        }
    }

    /// Forgets a closed listener unless another one already took its port.
    func closed(_ listener: ProxyListenerID, at url: URL) {
        guard let port = url.port else {
            return
        }
        Self.routes.withLock { routes in
            if let route = routes[port], route.host === self, route.listener == listener {
                routes.removeValue(forKey: port)
            }
        }
    }

    /// Declares `tokens` the access tokens of the tenant tagged `tag`: a listener another tenant owns answers a request
    /// carrying one with 500 and counts it in `ProxyCounters.foreignToken`.
    package func claim(tokens: [String], forTenant tag: String) async throws(HarnessFailure) {
        _ = try await peer.send("claim_tokens", ["tenant": .string(tag), "tokens": .array(tokens.map { .string($0) })])
    }

    /// Stops the process: every listener closes and the requests they still handle are cancelled, their connections
    /// closed without an answer; returns how many requests that cancelled and how the process exited.
    ///
    /// The input closes and the exit is awaited even when the shutdown command fails (the process already died), so
    /// no process outlives the call.
    package func stop() async throws(HarnessFailure) -> ProxyHostStop {
        defer { Self.routes.withLock { $0 = $0.filter { $0.value.host !== self } } }
        let cancelled: Int
        do throws(HarnessFailure) {
            let result = try await peer.send("shutdown")
            cancelled = try Self.decoded("shutdown result") { () throws(JSONDecodingError) in
                try result.decode(Int.self, at: "cancelled")
            }
        } catch {
            await peer.stop()
            throw error
        }
        await peer.stop()
        return ProxyHostStop(cancelledRequests: cancelled, exit: await peer.process.exited())
    }

    /// Sends a listener command: `arguments` with the listener's identifier added.
    func send(_ command: String, to listener: ProxyListenerID, _ arguments: JSONObject = [:]) async throws(HarnessFailure) -> JSONView {
        var addressed = arguments
        addressed["listener"] = .number(JSONNumber(listener.rawValue))
        return try await peer.send(command, .object(addressed))
    }

    /// Runs a decoding closure and maps its error to a harness failure naming `what`.
    static func decoded<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }

    /// The identifier and port of a listener the host opened.
    private struct OpenedListener {
        /// The host's number for it.
        let listener: Int
        /// The port it listens on.
        let port: Int
        /// The clock it reports it waits on.
        let clock: String
    }

    /// The owner of a port. The registry must not extend a proxy process's lifetime.
    private struct Route {
        /// The process that opened it.
        weak var host: ProxyHost?
        /// The listener on that process.
        let listener: ProxyListenerID
    }
}

/// Who a listener belongs to, which decides whether it guards against other tests' credentials.
package enum ListenerOwner: Sendable, Equatable {
    /// No tenant: the listener forwards every token (a relay, a proxy in front of an exclusive server).
    case unowned
    /// The tenant tagged `tag`, whose users' access `tokens` are known so far; tokens it gets later through logins,
    /// registrations and refreshes on the listener are learned, others are claimed with `ProxyHost.claim`.
    case tenant(tag: String, tokens: [String])
}

/// The identifier the host gave a listener.
package struct ProxyListenerID: Sendable, Equatable, Hashable {
    /// The host's number.
    package let rawValue: Int
}

/// How a host stopped.
package struct ProxyHostStop: Sendable, Equatable {
    /// The requests its listeners still handled, cancelled by the stop.
    package let cancelledRequests: Int
    /// How the process exited: by itself (`exited(0)`) after the cancelled requests, never by a kill.
    package let exit: ProcessExit
}

/// The host of the test process, launched once (single flight) and replaced when it died.
///
/// The launch runs in a task of its own, not the caller's, so a cancelled first caller does not fail the others.
private actor SharedProxyHost {
    /// The process-wide instance.
    static let instance = SharedProxyHost()

    /// The launch, running or finished, of the current host.
    private var launch: Task<Result<ProxyHost, HarnessFailure>, Never>?

    /// The running host, launched now when there is none or the last one died.
    func host() async throws(HarnessFailure) -> ProxyHost {
        let first = startedLaunch()
        switch await first.value {
        case .success(let host) where host.exit == nil:
            return host
        case .success:
            forget(first)
            return try await startedLaunch().value.get()
        case .failure(let error):
            forget(first)
            throw error
        }
    }

    /// The current launch, started now when there is none.
    private func startedLaunch() -> Task<Result<ProxyHost, HarnessFailure>, Never> {
        if let launch {
            return launch
        }
        let started = Task { () async -> Result<ProxyHost, HarnessFailure> in
            do throws(HarnessFailure) {
                return .success(try await ProxyHost.launch())
            } catch {
                return .failure(error)
            }
        }
        launch = started
        return started
    }

    /// Drops `finished` (a failed launch or a host that died) unless a newer launch already replaced it.
    private func forget(_ finished: Task<Result<ProxyHost, HarnessFailure>, Never>) {
        if launch == finished {
            launch = nil
        }
    }
}
