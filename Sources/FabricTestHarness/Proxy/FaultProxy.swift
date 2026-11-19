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
/// The server's timers run on the listener's clock too, so no test waits for one: `/sync` long polls end on it
/// (`LongPollMode.virtual`, every tenant's listener unless it opts out), tokens expire on it (`expireAccessToken`,
/// `expireRefreshToken`), `unsigned.age` and the `Date` header can come from it (`setServerTime`) and a rate limit
/// refills on it (`ProxyFault.rateLimit`).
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

    /// Opens a listener in front of `upstream` whose request log holds the last `logLimit` requests and whose long
    /// polls end as `longPoll` says, listening on `port` (an ephemeral port when `nil`, the only reason a caller gives
    /// one being an address a server must advertise before the proxy exists), on the host `hosting` names.
    package static func start(
        upstream: URL, clock: ProxyClock = .real, port: UInt16? = nil, logLimit: Int = defaultLogLimit,
        longPoll: LongPollMode = .upstream, hosting: ProxyHosting = .shared
    ) async throws(HarnessFailure) -> FaultProxy {
        switch hosting {
        case .shared:
            return try await ProxyHost.shared().open(
                upstream: upstream, clock: clock, port: port, logLimit: logLimit, longPoll: longPoll)
        case .own:
            let host = try await ProxyHost.launch()
            do throws(HarnessFailure) {
                let opened = try await host.open(
                    upstream: upstream, clock: clock, port: port, logLimit: logLimit, longPoll: longPoll)
                return FaultProxy(url: opened.url, clock: opened.clock, host: host, listener: opened.listener, hosting: .own)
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

    /// Removes one rule. A `rewrite` rule rewrites no answer from then on, also not the answer of a request it matched
    /// before and that is still in flight (a long poll that began while the rule was there), so a fault the test ends
    /// reaches the client no more.
    package func removeRule(_ rule: ProxyRuleID) async throws(HarnessFailure) {
        _ = try await host.send("remove_rule", to: listener, ["rule": .number(JSONNumber(rule.rawValue))])
    }

    /// Removes every rule; as with `removeRule(_:)`, no answer still in flight is rewritten afterwards.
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
    ///
    /// A listener opened with `LongPollMode.realLongPoll(reason:)` refuses them with
    /// `CounterpartFailure.Kind.syncCountsRefused`: its shared server ends its long polls, so another tenant's
    /// activity could change how many `/sync` requests the client made.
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
    /// listener answered them 421 without counting, logging or forwarding them. A reset leaves this count, and every
    /// listener answers it, one whose `counters()` are refused (`LongPollMode.realLongPoll(reason:)`) included.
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

    /// What the proxy holds back right now, with the mark of the listener's changes at that reading.
    package func pendingMarked() async throws(HarnessFailure) -> (pending: ProxyPending, mark: ProxyChangeMark) {
        let result = try await host.send("pending", to: listener)
        return (try Self.pending(of: result, what: "pending"), try Self.mark(of: result, what: "pending"))
    }

    /// Waits until anything happened at the listener after the reading `mark` came with (a request arrived, parked,
    /// ended or was abandoned, a hold or its clock moved), at once when something already did; returns the new mark.
    /// A settle that sees its client and the listener disagree waits here instead of reading both again in a loop.
    package func awaitChange(since mark: ProxyChangeMark) async throws(HarnessFailure) -> ProxyChangeMark {
        let result = try await host.send("await_change", to: listener, ["since": .number(JSONNumber(mark.version))])
        return try Self.mark(of: result, what: "await_change")
    }

    /// Decodes the change mark of a pending reading.
    private static func mark(of result: JSONView, what: String) throws(HarnessFailure) -> ProxyChangeMark {
        try ProxyHost.decoded(what) { () throws(JSONDecodingError) in ProxyChangeMark(version: try result.decode(Int.self, at: "version")) }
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

    /// Tells the listener that the test wrote at its server outside every listener (a message sent straight to
    /// tuwunel): every parked virtual long poll of the listener's tenant, or of its upstream when it has no tenant, asks
    /// the server again with `timeout=0` before it counts as parked, so news of that write is never on its way while a
    /// settle reads the poll as parked (`LongPollMode.virtual`). `Timeline.settle()` sends it at every running host's
    /// listener before it reads any.
    package func noteWrite() async throws(HarnessFailure) {
        _ = try await host.send("note_write", to: listener)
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

    /// Makes the access token `token` expire once the listener's clock has moved `delay` past now: every later request
    /// carrying it is answered 401 `M_UNKNOWN_TOKEN` with `soft_logout` as `logout` says, without reaching the server,
    /// as a server answers a token past its lifetime. `POST /refresh` is exempt (the spec does not authenticate it), and
    /// the server still holds the token valid, so the refresh a soft logout calls for reaches it and gets new tokens.
    package func expireAccessToken(_ token: String, after delay: Duration = .zero, logout: LogoutKind) async throws(HarnessFailure) {
        _ = try await host.send("expire_access_token", to: listener, Self.expiry(of: token, after: delay, logout: logout))
    }

    /// Makes every access token an answer through the listener issues from now on (a login, a registration, a refresh)
    /// expire `lifetime` after that answer on the listener's clock, as `expireAccessToken` does for one token: the instant
    /// a server with that lifetime refuses it, with no command per token.
    package func expireIssuedAccessTokens(after lifetime: Duration, logout: LogoutKind) async throws(HarnessFailure) {
        _ = try await host.send(
            "expire_issued_access_tokens", to: listener,
            ["after_milliseconds": .number(JSONNumber(lifetime.wholeMilliseconds)), "soft_logout": .bool(logout == .soft)])
    }

    /// Makes the refresh token `token` expire once the listener's clock has moved `delay` past now: every later
    /// `POST /refresh` naming it is answered 401 `M_UNKNOWN_TOKEN` with `soft_logout` as `logout` says, without reaching
    /// the server (a refresh token past `refresh_token_ttl`; `.hard` is `refresh_token_hard_logout`).
    package func expireRefreshToken(_ token: String, after delay: Duration = .zero, logout: LogoutKind) async throws(HarnessFailure) {
        _ = try await host.send("expire_refresh_token", to: listener, Self.expiry(of: token, after: delay, logout: logout))
    }

    /// Sets where the `unsigned.age` of every event in the listener's answers (`age`) and their `Date` header (`date`)
    /// come from (`ServerTimeSource`); `.fromVirtualClock` needs a listener on the virtual clock.
    package func setServerTime(age: ServerTimeSource, date: ServerTimeSource) async throws(HarnessFailure) {
        _ = try await host.send("set_server_time", to: listener, ["age": .string(age.wire), "date": .string(date.wire)])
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

    /// Closes the listening socket, so new connections are refused (connectivity before a send), and keeps its port
    /// taken by a socket that does not listen, so no other listener can take the port before `accept()`. The
    /// connections clients keep alive are closed too (an idle one at once, a busy one after its answer), so every
    /// request made from now on is refused before a byte of it is written.
    package func refuse() async throws(HarnessFailure) {
        _ = try await host.send("refuse", to: listener)
    }

    /// Listens again on the port `refuse()` kept.
    package func accept() async throws(HarnessFailure) {
        _ = try await host.send("accept", to: listener)
    }

    /// Closes the listener: its port stops listening and every request it still handles (held, black-holed, delayed
    /// or waiting for the server) is cancelled and its connection closed without an answer. Returns how many requests
    /// that cancelled. A listener on its own host also ends the host.
    package func close() async throws(HarnessFailure) -> Int {
        let result = try await host.send("close_listener", to: listener)
        host.closed(listener, at: url)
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

    /// The arguments of an expiry command.
    private static func expiry(of token: String, after delay: Duration, logout: LogoutKind) -> JSONObject {
        [
            "token": .string(token), "after_milliseconds": .number(JSONNumber(delay.wholeMilliseconds)),
            "soft_logout": .bool(logout == .soft),
        ]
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
                abandoned: try result.decode(Int.self, at: "abandoned"),
                nextDeadline: try nullable(Int.self, at: "next_deadline_milliseconds", in: result).map { .milliseconds($0) },
                frozen: try result.decode(Bool.self, at: "frozen") ? .frozen : .serving,
                finishing: try result.decode(Int.self, at: "finishing"),
                received: try result.decode(Int.self, at: "received"))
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
            faults: try entry.decode([String].self, at: "faults"),
            wallStarted: try nullable(Int64.self, at: "wall_started_ms", in: entry).map { Double($0) / 1_000 },
            wallSeconds: try nullable(Int64.self, at: "wall_ms", in: entry).map { Double($0) / 1_000 })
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
    /// Open requests whose client closed its connection.
    case abandoned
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
        case .abandoned: ["measure": "abandoned"]
        case .finishing: ["measure": "finishing"]
        }
    }
}

extension PendingMeasure {
    /// The measure's count in `pending`, as `FaultProxy.awaitPending` compares it.
    package func count(in pending: ProxyPending) -> Int {
        switch self {
        case .holds: pending.holds.count
        case .holdsNamed(let name): pending.holds.filter { $0 == name }.count
        case .waiting: pending.waitingMilliseconds.count
        case .blackHoles: pending.blackHoles
        case .open: pending.inFlight
        case .parked: pending.parked
        case .abandoned: pending.abandoned
        case .finishing: pending.finishing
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

/// How a listener's `/sync` long polls end (ES 1.13.3).
///
/// A long poll a shared server ends could end early because of another tenant (tuwunel 1.9.3 did not, in the one-off
/// probe of ES 1.13.1, but nothing holds it to that), so a client's `/sync` count would not be the test's own. A
/// virtual long poll depends only on the test's events and its advances.
package enum LongPollMode: Sendable, Equatable {
    /// Forwarded as they are and ended by the server, and counted: for an upstream no other test reaches (an exclusive
    /// `TuwunelInstance`, a `CannedUpstream`), where only the test's own events end one.
    case upstream
    /// Ended on the listener's clock: the server is asked first with `timeout=0`, and an answer with news goes to the
    /// client at once; after an empty one it is asked with a long timeout, an answer with news goes to the client at
    /// once, an empty one is swallowed and the server asked again, and when the clock reaches the request's timeout
    /// the client gets the server's `timeout=0` answer, an empty one with `next_batch` equal to its `since`.
    ///
    /// The request counts as parked only while the server's last empty answer to it was built after every write the
    /// server had answered so far: the listeners of a tenant count the server's answers to requests that may write
    /// (any method but GET, HEAD and OPTIONS, and the client's own `/sync`, which sets presence) and the writes a test
    /// notes (`noteWrite()`). An empty `timeout=0` answer with a write answered while it was out is asked again, and a
    /// write answered while the request is parked makes it ask again with `timeout=0`, passing on an answer with news.
    /// So news of such a write is never on its way while a settle reads the request as parked (CR-W13-165). Not counted:
    /// a presence refresh tuwunel makes at a `/sync` of the listener's own once the user's presence is 30 s old in real
    /// time, and the writes of a counterpart that writes on its own while a settle runs. A client whose filter asks
    /// for no presence (Fabric's agent) gets every `/sync` answer without `presence`, so presence alone is no news for
    /// it and that refresh never ends its long poll (tuwunel 1.9.3 sends it presence anyway).
    case virtual
    /// Forwarded to a shared server, which ends them: the listener refuses its `counters()`
    /// (`CounterpartFailure.Kind.syncCountsRefused`). Lint L24 allowlists every use; `reason` says why the test needs
    /// the server's own long poll.
    case realLongPoll(reason: String)
}

/// Whether a token the listener expires logs its device out softly or hard (the `soft_logout` of the 401).
package enum LogoutKind: Sendable, Equatable {
    /// `soft_logout: true`: the client may refresh or sign in again and keep the device and its keys.
    case soft
    /// `soft_logout: false`: the device is gone.
    case hard
}

/// Which clock the proxy's delays wait on.
package enum ProxyClock: String, Sendable, Equatable {
    /// Real time.
    case real
    /// Time that moves only through `FaultProxy.advanceClock`.
    case virtual
}
