internal import FabricJSON
package import Foundation

/// A fault-injecting reverse proxy between Fabric and tuwunel: one test's listener on a `ProxyHost` (ES 1.13.3, DC 20.3).
///
/// The proxy is `Tests/Peers/proxy/fault_proxy.py` (aiohttp) controlled over JSON lines; one process serves the
/// listeners of every test of the test process, each with its own port, upstream, rules, profiles, counters, request
/// log, guest rules and clock. Fabric talks to `url`, the listener forwards to the server and applies the rules and
/// profiles set here. Rules delay (including the first byte of an answer), swallow, drop after forwarding, replace,
/// throttle, duplicate, hold, rewrite, truncate and route a path to another address; profiles make the whole server
/// lazy, hostile, skewed or minimal. Answers pass through as they came, redirects included, so a browser behind the
/// proxy follows them itself and keeps their cookies. Counters tell what the client did, per path and per token.
///
/// Waits can run on a `ProxyClock.virtual` clock that only moves when the test calls `advanceClock`, so a test
/// can show that an answer is withheld for 90 seconds in a fraction of a second. Nothing here polls: a test waits for
/// the listener's state with `awaitPending`, `awaitParked` and `finishedLog`, which the proxy answers when it holds.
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
    /// The process serving the listener.
    package let host: ProxyHost
    /// The host's identifier of this listener.
    package let listener: ProxyListenerID
    /// Whether `stop()` also ends the host.
    private let hosting: ProxyHosting

    /// How many requests the log holds by default: the oldest entry goes once a new one would exceed it, so a run of
    /// thousands of rounds keeps a bounded log while a test reads the requests of its last few.
    package static let defaultLogLimit = 20_000

    /// The handle of listener `listener` of `host`, at `url`.
    init(url: URL, clock: ProxyClock, host: ProxyHost, listener: ProxyListenerID, hosting: ProxyHosting = .shared) {
        self.url = url
        self.clock = clock
        self.host = host
        self.listener = listener
        self.hosting = hosting
    }

    /// Opens a listener in front of `upstream` whose request log holds the last `logLimit` requests, listening on
    /// `port` (an ephemeral port when `nil`, the only reason a caller gives one being an address a server must
    /// advertise before the proxy exists), on the host `hosting` names.
    package static func start(
        upstream: URL, clock: ProxyClock = .real, port: UInt16? = nil, logLimit: Int = defaultLogLimit,
        hosting: ProxyHosting = .shared
    ) async throws(HarnessFailure) -> FaultProxy {
        switch hosting {
        case .shared:
            return try await ProxyHost.shared().open(upstream: upstream, clock: clock, port: port, logLimit: logLimit)
        case .own:
            let host = try await ProxyHost.launch()
            do throws(HarnessFailure) {
                let opened = try await host.open(upstream: upstream, clock: clock, port: port, logLimit: logLimit)
                return FaultProxy(url: opened.url, clock: clock, host: host, listener: opened.listener, hosting: .own)
            } catch {
                _ = try? await host.stop()
                throw error
            }
        }
    }

    /// Adds a rule and returns its identifier; `times` limits how many requests it affects.
    @discardableResult
    package func addRule(_ match: ProxyMatch, _ fault: ProxyFault, times: Int? = nil) async throws(HarnessFailure) -> ProxyRuleID {
        var arguments: JSONObject = ["match": match.json, "fault": fault.json]
        if let times {
            arguments["times"] = .number(JSONNumber(times))
        }
        let result = try await host.send("add_rule", to: listener, arguments)
        return try ProxyHost.decoded("add_rule result") { () throws(JSONDecodingError) in
            ProxyRuleID(rawValue: try result.decode(Int.self, at: "rule"))
        }
    }

    /// Removes one rule.
    package func removeRule(_ rule: ProxyRuleID) async throws(HarnessFailure) {
        _ = try await host.send("remove_rule", to: listener, ["rule": .number(JSONNumber(rule.rawValue))])
    }

    /// Removes every rule.
    package func clearRules() async throws(HarnessFailure) {
        _ = try await host.send("clear_rules", to: listener)
    }

    /// Replaces the active profiles; `clients` says whose requests they change (every client unless narrowed).
    package func setProfiles(_ profiles: [ProxyProfile], for clients: ProfileClients = .everyClient) async throws(HarnessFailure) {
        var arguments: JSONObject = ["profiles": .array(profiles.map(\.json))]
        switch clients {
        case .everyClient:
            break
        case .userAgentPrefix(let prefix):
            arguments["user_agent_prefix"] = .string(prefix)
        }
        _ = try await host.send("set_profiles", to: listener, arguments)
    }

    /// The request counts so far.
    package func counters() async throws(HarnessFailure) -> ProxyCounters {
        let result = try await host.send("counters", to: listener)
        return try ProxyHost.decoded("counters") { () throws(JSONDecodingError) in try ProxyCounters(result) }
    }

    /// Resets counters and the request log.
    package func resetCounters() async throws(HarnessFailure) {
        _ = try await host.send("reset_counters", to: listener)
    }

    /// The stray requests the listener refused so far, per `METHOD path`: those naming another address than its own or
    /// carrying a Fetch-metadata header (`Sec-Fetch-*`), which local processes probing new loopback ports send. The
    /// listener answered them 421 without counting, logging or forwarding them; a reset leaves this count.
    package func strays() async throws(HarnessFailure) -> [String: Int] {
        let result = try await host.send("strays", to: listener)
        return try ProxyHost.decoded("strays") { () throws(JSONDecodingError) in
            try Dictionary(
                uniqueKeysWithValues: result.members().map { member throws(JSONDecodingError) in
                    (member.key.rawValue, try member.value.decode(Int.self))
                })
        }
    }

    /// The requests the proxy received since log position `since`, those it is still handling included.
    ///
    /// An entry in flight may not have its status yet, and its byte count may still grow: a test that inspects
    /// what the proxy answered reads `finishedLog(since:where:)` instead, while one that counts what the client sent
    /// reads this one.
    package func log(since: Int = 0) async throws(HarnessFailure) -> [ProxyLogEntry] {
        let result = try await host.send("log", to: listener, ["since": .number(JSONNumber(since))])
        return try ProxyHost.decoded("log") { () throws(JSONDecodingError) in
            try result.member("entries").elements().map { entry throws(JSONDecodingError) in try Self.entry(entry) }
        }
    }

    /// The index the next logged request gets: a mark that `log(since:)` and `finishedLog(since:)` read the later
    /// requests from. The number of entries `log()` returns is no such mark: it stops growing at the log's limit
    /// while indices go on, so a mark taken from it would also select earlier requests (and fetching the whole log
    /// to count it costs a long run more each round).
    package func logMark() async throws(HarnessFailure) -> Int {
        let result = try await host.send("log_mark", to: listener)
        return try ProxyHost.decoded("log_mark result") { () throws(JSONDecodingError) in try result.decode(Int.self, at: "mark") }
    }

    /// The requests logged since `since` that `selected` picks, once the proxy has finished every one of them.
    ///
    /// A request whose answer the proxy is still waiting for (from the server, a delay or a hold) is logged
    /// without its status, and one answered through a delayed, throttled or truncated body is marked finished
    /// only after its last byte. The picked entries are those logged when the call reads the log; when some are in
    /// flight, the proxy answers `await_finished` once each of them finished (no polling, no deadline), so a test
    /// inspects final statuses and byte counts however slow the machine is, while requests it does not pick (a long
    /// poll, a black hole) may stay in flight.
    ///
    /// ```swift
    /// let refreshes = try await proxy.finishedLog(since: mark) { $0.path.hasPrefix("/_tuwunel/oidc/token") }
    /// ```
    package func finishedLog(
        since: Int = 0, where selected: (ProxyLogEntry) -> Bool = { _ in true }
    ) async throws(HarnessFailure) -> [ProxyLogEntry] {
        let picked = try await log(since: since).filter(selected)
        let unfinished = picked.filter { $0.progress == .inFlight }.map(\.index)
        guard !unfinished.isEmpty else {
            return picked
        }
        let result = try await host.send(
            "await_finished", to: listener, ["indices": .array(unfinished.map { .number(JSONNumber($0)) })])
        let finished = try ProxyHost.decoded("await_finished result") { () throws(JSONDecodingError) in
            try result.member("entries").elements().map { entry throws(JSONDecodingError) in try Self.entry(entry) }
        }
        let byIndex = Dictionary(finished.map { ($0.index, $0) }) { _, last in last }
        return picked.map { byIndex[$0.index] ?? $0 }
    }

    /// The answers `ProxyFault.record` rules kept, in the order they were answered.
    package func recordedResponses() async throws(HarnessFailure) -> [RecordedResponse] {
        let result = try await host.send("recorded", to: listener)
        return try ProxyHost.decoded("recorded") { () throws(JSONDecodingError) in
            try result.member("responses").elements().map { element throws(JSONDecodingError) in
                RecordedResponse(
                    path: try element.decode(String.self, at: "path"), status: try element.decode(Int.self, at: "status"),
                    body: try element.decode(String.self, at: "body"))
            }
        }
    }

    /// What the proxy holds back right now.
    package func pending() async throws(HarnessFailure) -> ProxyPending {
        try Self.pending(of: try await host.send("pending", to: listener), what: "pending")
    }

    /// Waits until `measure` reaches `count`, and returns what the proxy holds back then.
    ///
    /// The proxy answers when the condition holds, checking it at every change of its state, so there is no polling
    /// and no deadline; closing the listener meanwhile fails the wait.
    ///
    /// ```swift
    /// try await proxy.awaitPending(.blackHoles, .atLeast(1))
    /// ```
    @discardableResult
    package func awaitPending(_ measure: PendingMeasure, _ count: PendingCount) async throws(HarnessFailure) -> ProxyPending {
        var arguments = measure.json
        switch count {
        case .atLeast(let value): arguments["at_least"] = .number(JSONNumber(value))
        case .exactly(let value): arguments["equals"] = .number(JSONNumber(value))
        }
        return try Self.pending(of: try await host.send("await_pending", to: listener, arguments), what: "await_pending")
    }

    /// Waits until every request the listener has open is parked (held on its clock, by a hold, a black hole or a
    /// freeze), so nothing more happens at the proxy until the test advances the clock or releases something; `count`
    /// additionally asks for exactly that many open requests. Returns what the proxy holds back then.
    ///
    /// This is the proxy's half of a settle: a host that has `count` exchanges in flight is settled with its server
    /// when the listener reports `count` open and `count` parked (docs/TESTING.md section 2, Processes).
    @discardableResult
    package func awaitParked(_ count: ParkedCount) async throws(HarnessFailure) -> ProxyPending {
        var arguments: JSONObject = [:]
        switch count {
        case .everyOpenRequest: break
        case .exactly(let value): arguments["equals"] = .number(JSONNumber(value))
        }
        return try Self.pending(of: try await host.send("await_parked", to: listener, arguments), what: "await_parked")
    }

    /// Releases the held responses named `name`, or every held response when `name` is `nil`; returns how many.
    @discardableResult
    package func release(name: String? = nil) async throws(HarnessFailure) -> Int {
        let result = try await host.send("release", to: listener, name.map { ["name": .string($0)] } ?? [:])
        return try ProxyHost.decoded("release result") { () throws(JSONDecodingError) in
            try result.decode(Int.self, at: "released")
        }
    }

    /// Moves the virtual clock forward, waking every delay, throttle step and poll interval whose time came. Fails on
    /// a real clock.
    package func advanceClock(by duration: Duration) async throws(HarnessFailure) {
        _ = try await host.send("advance_clock", to: listener, ["milliseconds": .number(JSONNumber(duration.wholeMilliseconds))])
    }

    /// Freezes the listener as if the server stopped: every request, arriving or in flight, parks before it is
    /// forwarded and before its answer is written, until `thaw()`.
    package func freeze() async throws(HarnessFailure) {
        _ = try await host.send("freeze", to: listener)
    }

    /// Ends a freeze: the parked requests go on where they stopped.
    package func thaw() async throws(HarnessFailure) {
        _ = try await host.send("thaw", to: listener)
    }

    /// Closes the listening socket, so new connections are refused (connectivity before a send).
    package func refuse() async throws(HarnessFailure) {
        _ = try await host.send("refuse", to: listener)
    }

    /// Opens the listening socket again on the same port.
    package func accept() async throws(HarnessFailure) {
        _ = try await host.send("accept", to: listener)
    }

    /// Closes the listener: its port stops listening and every request it still handles (held, black-holed, delayed
    /// or waiting for the server) is cancelled and its connection closed without an answer. Returns how many requests
    /// that cancelled. A listener on its own host also ends the host.
    package func close() async throws(HarnessFailure) -> Int {
        let result = try await host.send("close_listener", to: listener)
        let cancelled = try ProxyHost.decoded("close_listener result") { () throws(JSONDecodingError) in
            try result.decode(Int.self, at: "cancelled")
        }
        switch hosting {
        case .shared:
            break
        case .own:
            _ = try await host.stop()
        }
        return cancelled
    }

    /// Closes the listener as `close()` does and returns once it is closed; a listener whose host already died is
    /// closed with it, and a listener on its own host returns once the host process is gone.
    package func stop() async {
        do throws(HarnessFailure) {
            _ = try await close()
        } catch {
            /* The host died (its exit closed every listener) or failed to answer; an own host is still ended. */
            switch hosting {
            case .shared:
                break
            case .own:
                _ = try? await host.stop()
            }
        }
    }

    /// Decodes a pending-state answer.
    private static func pending(of result: JSONView, what: String) throws(HarnessFailure) -> ProxyPending {
        try ProxyHost.decoded(what) { () throws(JSONDecodingError) in
            ProxyPending(
                waitingMilliseconds: try result.member("waiting").elements().map { element throws(JSONDecodingError) in
                    try element.decode(Int.self, at: "remaining_milliseconds")
                },
                holds: try result.member("holds").elements().map { element throws(JSONDecodingError) in
                    try element.decodeIfPresent(String.self, at: "name")
                },
                blackHoles: try result.decode(Int.self, at: "black_holes"),
                inFlight: try result.decode(Int.self, at: "open"),
                parked: try result.decode(Int.self, at: "parked"),
                nextDeadline: try nullable(Int.self, at: "next_deadline_milliseconds", in: result).map { .milliseconds($0) },
                frozen: try result.decode(Bool.self, at: "frozen") ? .frozen : .serving,
                finishing: try result.decode(Int.self, at: "finishing"))
        }
    }

    /// Decodes one log entry.
    private static func entry(_ entry: JSONView) throws(JSONDecodingError) -> ProxyLogEntry {
        ProxyLogEntry(
            index: try entry.decode(Int.self, at: "index"),
            method: try entry.decode(String.self, at: "method"),
            path: try entry.decode(String.self, at: "path"),
            query: try query(of: entry),
            accessToken: try nullable(String.self, at: "token", in: entry),
            range: try entry.decodeIfPresent(String.self, at: "range"),
            ifRange: try entry.decodeIfPresent(String.self, at: "if_range"),
            status: try nullable(Int.self, at: "status", in: entry),
            progress: try entry.decode(Bool.self, at: "finished") ? .finished : .inFlight,
            bytesIn: try entry.decode(Int.self, at: "bytes_in"),
            bytesOut: try entry.decode(Int.self, at: "bytes_out"),
            faults: try entry.decode([String].self, at: "faults"))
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
}

/// Which host a `FaultProxy.start` listener lives on.
package enum ProxyHosting: Sendable, Equatable {
    /// The host the test process shares (`ProxyHost.shared()`): opening and closing the listener costs a command.
    case shared
    /// A host launched for this listener alone and ended with it, for a run that must see the proxy process gone.
    case own
}

/// What `FaultProxy.awaitPending` counts.
package enum PendingMeasure: Sendable, Equatable {
    /// Held responses.
    case holds
    /// Held responses of the hold named this.
    case holdsNamed(String)
    /// Sleepers on the virtual clock (delays, throttle steps, poll intervals).
    case waiting
    /// Requests swallowed by a black hole so far.
    case blackHoles
    /// Requests received and not yet fully written back.
    case open
    /// Open requests parked on what only the test ends.
    case parked
    /// `finishedLog` calls the proxy holds until entries they picked finish.
    case finishing

    /// The command's arguments naming the measure.
    var json: JSONObject {
        switch self {
        case .holds: ["measure": "holds"]
        case .holdsNamed(let name): ["measure": "holds", "name": .string(name)]
        case .waiting: ["measure": "waiting"]
        case .blackHoles: ["measure": "black_holes"]
        case .open: ["measure": "open"]
        case .parked: ["measure": "parked"]
        case .finishing: ["measure": "finishing"]
        }
    }
}

/// The count a `FaultProxy.awaitPending` measure must reach.
package enum PendingCount: Sendable, Equatable {
    /// This many or more.
    case atLeast(Int)
    /// Exactly this many.
    case exactly(Int)
}

/// What `FaultProxy.awaitParked` waits for.
package enum ParkedCount: Sendable, Equatable {
    /// Every open request parked, however many there are (none included).
    case everyOpenRequest
    /// Exactly this many open requests, every one parked.
    case exactly(Int)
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
