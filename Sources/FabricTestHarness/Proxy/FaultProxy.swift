internal import FabricJSON
package import Foundation

/// A fault-injecting reverse proxy between Fabric and tuwunel, one per test that needs one (ES 1.13.3, DC 20.3).
///
/// The proxy is `Tests/Peers/proxy/fault_proxy.py` (aiohttp) controlled over JSON lines. Fabric talks to
/// `url`, the proxy forwards to the server and applies the rules and profiles set here. Rules delay (including
/// the first byte of an answer), swallow, drop after forwarding, replace, throttle, duplicate, hold, rewrite,
/// truncate and route a path to another address; profiles make the whole server lazy, hostile, skewed or
/// minimal. Answers pass through as they came, redirects included, so a browser behind the proxy follows them
/// itself and keeps their cookies. Counters tell what the client did, per path and per token.
///
/// Waits can run on a `ProxyClock.virtual` clock that only moves when the test calls `advanceClock`, so a test
/// can show that an answer is withheld for 90 seconds in a fraction of a second.
///
/// ```swift
/// let proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: .virtual)
/// try await proxy.addRule(.exactPath("/_matrix/client/v3/sync"), .delay(.seconds(90), at: .firstByte))
/// ```
package struct FaultProxy: Sendable {
    /// The address clients use: `http://127.0.0.1:<port>`.
    package let url: URL
    /// Which clock delays wait on.
    package let clock: ProxyClock
    /// The JSON-line connection to the proxy process.
    package let peer: JSONLinePeer

    /// How many requests the log holds by default: the oldest entry goes once a new one would exceed it, so a run of
    /// thousands of rounds keeps a bounded log while a test reads the requests of its last few.
    package static let defaultLogLimit = 20_000

    /// Starts a proxy in front of `upstream` whose request log holds the last `logLimit` requests, listening on `port`
    /// (an ephemeral port when `nil`, the only reason a caller gives one being an address a server must advertise
    /// before the proxy exists).
    package static func start(
        upstream: URL, clock: ProxyClock = .real, port: UInt16? = nil, logLimit: Int = defaultLogLimit
    ) async throws(HarnessFailure) -> FaultProxy {
        let environment = HarnessEnvironment.current
        let peer = try await PythonPeer.launch(
            name: "fault-proxy", script: "proxy/fault_proxy.py",
            arguments: [
                "--upstream", upstream.absoluteString, "--clock", clock.rawValue, "--spec-dir",
                environment.specDirectory.path(), "--log-limit", String(logLimit),
            ] + (port.map { ["--port", String($0)] } ?? []))
        do throws(HarnessFailure) {
            let listening = try await peer.waitForEvent(named: "listening")
            let port = try Self.decoded("listening event") { () throws(JSONDecodingError) in
                try listening.data.decode(Int.self, at: "port")
            }
            guard let url = URL(string: "http://127.0.0.1:\(port)") else {
                throw HarnessFailure.malformed(what: "listening event", reason: "port \(port) does not form a URL")
            }
            return FaultProxy(url: url, clock: clock, peer: peer)
        } catch {
            await peer.stop()
            throw error
        }
    }

    /// Adds a rule and returns its identifier; `times` limits how many requests it affects.
    @discardableResult
    package func addRule(_ match: ProxyMatch, _ fault: ProxyFault, times: Int? = nil) async throws(HarnessFailure) -> ProxyRuleID {
        let arguments: JSONValue = .object(
            JSONObject(
                members: [
                    JSONObject.Member(key: "match", value: match.json),
                    JSONObject.Member(key: "fault", value: fault.json),
                ] + (times.map { [JSONObject.Member(key: "times", value: .number(JSONNumber($0)))] } ?? [])))
        let result = try await peer.send("add_rule", arguments)
        return try Self.decoded("add_rule result") { () throws(JSONDecodingError) in
            ProxyRuleID(rawValue: try result.decode(Int.self, at: "rule"))
        }
    }

    /// Removes one rule.
    package func removeRule(_ rule: ProxyRuleID) async throws(HarnessFailure) {
        _ = try await peer.send("remove_rule", ["rule": .number(JSONNumber(rule.rawValue))])
    }

    /// Removes every rule.
    package func clearRules() async throws(HarnessFailure) {
        _ = try await peer.send("clear_rules")
    }

    /// Replaces the active profiles; `clients` says whose requests they change (every client unless narrowed).
    package func setProfiles(_ profiles: [ProxyProfile], for clients: ProfileClients = .everyClient) async throws(HarnessFailure) {
        var arguments = [JSONObject.Member(key: "profiles", value: .array(profiles.map(\.json)))]
        switch clients {
        case .everyClient:
            break
        case .userAgentPrefix(let prefix):
            arguments.append(JSONObject.Member(key: "user_agent_prefix", value: .string(prefix)))
        }
        _ = try await peer.send("set_profiles", .object(JSONObject(members: arguments)))
    }

    /// The request counts so far.
    package func counters() async throws(HarnessFailure) -> ProxyCounters {
        let result = try await peer.send("counters")
        return try Self.decoded("counters") { () throws(JSONDecodingError) in try ProxyCounters(result) }
    }

    /// Resets counters and the request log.
    package func resetCounters() async throws(HarnessFailure) {
        _ = try await peer.send("reset_counters")
    }

    /// The requests the proxy received since log position `since`, those it is still handling included.
    ///
    /// An entry in flight may not have its status yet, and its byte count may still grow: a test that inspects
    /// what the proxy answered reads `finishedLog(since:timeout:where:)` instead, while one that counts what the
    /// client sent reads this one.
    package func log(since: Int = 0) async throws(HarnessFailure) -> [ProxyLogEntry] {
        let result = try await peer.send("log", ["since": .number(JSONNumber(since))])
        return try Self.decoded("log") { () throws(JSONDecodingError) in
            try result.member("entries").elements().map { entry throws(JSONDecodingError) in
                ProxyLogEntry(
                    index: try entry.decode(Int.self, at: "index"),
                    method: try entry.decode(String.self, at: "method"),
                    path: try entry.decode(String.self, at: "path"),
                    query: try Self.query(of: entry),
                    accessToken: try Self.nullable(String.self, at: "token", in: entry),
                    range: try entry.decodeIfPresent(String.self, at: "range"),
                    ifRange: try entry.decodeIfPresent(String.self, at: "if_range"),
                    status: try Self.nullable(Int.self, at: "status", in: entry),
                    progress: try entry.decode(Bool.self, at: "finished") ? .finished : .inFlight,
                    bytesIn: try entry.decode(Int.self, at: "bytes_in"),
                    bytesOut: try entry.decode(Int.self, at: "bytes_out"),
                    faults: try entry.decode([String].self, at: "faults"))
            }
        }
    }

    /// The index the next logged request gets: a mark that `log(since:)` and `finishedLog(since:)` read the later
    /// requests from. The number of entries `log()` returns is no such mark: it stops growing at the log's limit
    /// while indices go on, so a mark taken from it would also select earlier requests (and fetching the whole log
    /// to count it costs a long run more each round).
    package func logMark() async throws(HarnessFailure) -> Int {
        let result = try await peer.send("log_mark")
        return try Self.decoded("log_mark result") { () throws(JSONDecodingError) in try result.decode(Int.self, at: "mark") }
    }

    /// The requests logged since `since` that `selected` picks, once the proxy has finished every one of them.
    ///
    /// A request whose answer the proxy is still waiting for (from the server, a delay or a hold) is logged
    /// without its status, and one answered through a delayed, throttled or truncated body is marked finished
    /// only after its last byte. Polling until the picked entries are finished means a test inspects final
    /// statuses and byte counts however slow the machine is, while requests it does not pick (a long poll, a
    /// black hole) may stay in flight.
    ///
    /// ```swift
    /// let refreshes = try await proxy.finishedLog(since: mark) { $0.path.hasPrefix("/_tuwunel/oidc/token") }
    /// ```
    package func finishedLog(
        since: Int = 0, timeout: Duration = .seconds(10), where selected: (ProxyLogEntry) -> Bool = { _ in true }
    ) async throws(HarnessFailure) -> [ProxyLogEntry] {
        try await eventuallyFinds("the proxy finishes the requests it logged since \(since)", timeout: timeout) {
            let entries = try await log(since: since).filter(selected)
            return entries.allSatisfy { $0.progress == .finished } ? entries : nil
        }
    }

    /// The answers `ProxyFault.record` rules kept, in the order they were answered.
    package func recordedResponses() async throws(HarnessFailure) -> [RecordedResponse] {
        let result = try await peer.send("recorded")
        return try Self.decoded("recorded") { () throws(JSONDecodingError) in
            try result.member("responses").elements().map { element throws(JSONDecodingError) in
                RecordedResponse(
                    path: try element.decode(String.self, at: "path"), status: try element.decode(Int.self, at: "status"),
                    body: try element.decode(String.self, at: "body"))
            }
        }
    }

    /// What the proxy holds back right now.
    package func pending() async throws(HarnessFailure) -> ProxyPending {
        let result = try await peer.send("pending")
        return try Self.decoded("pending") { () throws(JSONDecodingError) in
            ProxyPending(
                waitingMilliseconds: try result.member("waiting").elements().map { element throws(JSONDecodingError) in
                    try element.decode(Int.self, at: "remaining_milliseconds")
                },
                holds: try result.member("holds").elements().map { element throws(JSONDecodingError) in
                    try element.decodeIfPresent(String.self, at: "name")
                },
                blackHoles: try result.decode(Int.self, at: "black_holes"),
                inFlight: try result.decode(Int.self, at: "in_flight"))
        }
    }

    /// Releases the held responses named `name`, or every held response when `name` is `nil`; returns how many.
    @discardableResult
    package func release(name: String? = nil) async throws(HarnessFailure) -> Int {
        let result = try await peer.send("release", name.map { ["name": .string($0)] } ?? [:])
        return try Self.decoded("release result") { () throws(JSONDecodingError) in
            try result.decode(Int.self, at: "released")
        }
    }

    /// Moves the virtual clock forward, waking the delays whose time came. Fails on a real clock.
    package func advanceClock(by duration: Duration) async throws(HarnessFailure) {
        _ = try await peer.send("advance_clock", ["milliseconds": .number(JSONNumber(duration.wholeMilliseconds))])
    }

    /// Closes the listening socket, so new connections are refused (connectivity before a send).
    package func refuse() async throws(HarnessFailure) {
        _ = try await peer.send("refuse")
    }

    /// Opens the listening socket again on the same port.
    package func accept() async throws(HarnessFailure) {
        _ = try await peer.send("accept")
    }

    /// Stops the proxy process with `SIGKILL` and returns once it is gone: it keeps nothing a test reads afterwards,
    /// and a proxy holding a black-holed or held request would not finish its own shutdown at the end of its input.
    package func stop() async {
        peer.process.send(.kill)
        _ = await peer.process.exited()
    }

    /// The member `key` of `object` as `Value`, `nil` when it is absent or `null` (the proxy writes `null` for a
    /// value it does not have yet).
    private static func nullable<Value: JSONDecodable>(
        _ type: Value.Type, at key: JSONKey, in object: JSONView
    ) throws(JSONDecodingError) -> Value? {
        guard let value = object[key], !value.isNull else {
            return nil
        }
        return try object.decode(type, at: key)
    }

    /// A log entry's `query` object as names and values (the proxy logs every parameter but the access token).
    private static func query(of entry: JSONView) throws(JSONDecodingError) -> [String: String] {
        var query: [String: String] = [:]
        for member in try entry.member("query").members() {
            query[member.key.rawValue] = try member.value.decode(String.self)
        }
        return query
    }

    /// Runs a decoding closure and maps its error to a harness failure naming `what`.
    private static func decoded<Value>(
        _ what: String, _ body: () throws(JSONDecodingError) -> Value
    ) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }
}

/// The identifier of a proxy rule.
package struct ProxyRuleID: Sendable, Equatable, Hashable {
    /// The number the proxy assigned.
    package let rawValue: Int
}

/// Which clock the proxy's delays wait on.
package enum ProxyClock: String, Sendable, Equatable {
    /// Real time.
    case real
    /// Time that moves only through `FaultProxy.advanceClock`.
    case virtual
}
