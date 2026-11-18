internal import FabricJSON

/// The proxy's request counts: per path, per operation and per access token for `/sync`.
///
/// `/sync` is counted per token and separated by whether the request carries `since`: two continuations in
/// flight for one token mean two sync loops, which is what C19, C55 and C75 forbid.
package struct ProxyCounters: Sendable, Equatable {
    /// Requests per `METHOD path`.
    package let requests: [String: Int]
    /// Requests per `METHOD path` with identifiers collapsed (`/rooms/{id}/send/{type}/{txn}`).
    package let operations: [String: Int]
    /// One entry per (token, since class) that issued a `/sync`.
    package let syncs: [SyncCount]
    /// Request bytes received from clients.
    package let bytesIn: Int
    /// Response bytes sent to clients.
    package let bytesOut: Int
    /// Requests carrying a guest token that the `guest_strict` rule refused (`M_GUEST_ACCESS_FORBIDDEN`).
    package let guestForbidden: Int
    /// Requests carrying an access token another tenant claimed, which the listener answered 500 instead of
    /// forwarding: a fixture asserts zero at teardown, so a test that leaked another test's credentials fails itself.
    package let foreignToken: Int

    /// Decodes the answer of the `counters` command.
    init(_ view: JSONView) throws(JSONDecodingError) {
        requests = try Self.counts(try view.member("requests"))
        operations = try Self.counts(try view.member("operations"))
        syncs = try view.member("syncs").elements().map { element throws(JSONDecodingError) in
            SyncCount(
                token: try element.decode(String.self, at: "token"),
                since: try SinceMatch.decode(try element.member("since")),
                total: try element.decode(Int.self, at: "total"),
                inFlight: try element.decode(Int.self, at: "in_flight"),
                maxInFlight: try element.decode(Int.self, at: "max_in_flight"))
        }
        bytesIn = try view.decode(Int.self, at: "bytes_in")
        bytesOut = try view.decode(Int.self, at: "bytes_out")
        guestForbidden = try view.decode(Int.self, at: "guest_forbidden")
        foreignToken = try view.decode(Int.self, at: "foreign_token")
    }

    /// The sync counts of `token` for requests of the given `since` class.
    package func sync(token: String, since: SinceMatch) -> SyncCount? {
        syncs.first { $0.token == token && $0.since == since }
    }

    /// Reads an object of integer counts.
    private static func counts(_ view: JSONView) throws(JSONDecodingError) -> [String: Int] {
        try Dictionary(
            uniqueKeysWithValues: view.members().map { member throws(JSONDecodingError) in
                (member.key.rawValue, try member.value.decode(Int.self))
            })
    }
}

/// The `/sync` requests of one access token and since class.
package struct SyncCount: Sendable, Equatable {
    /// The access token.
    package let token: String
    /// Whether these requests carried `since`.
    package let since: SinceMatch
    /// Requests seen.
    package let total: Int
    /// Requests being served now.
    package let inFlight: Int
    /// The most requests that were in flight at once.
    package let maxInFlight: Int
}

extension SinceMatch {
    /// Reads `present` or `absent`.
    fileprivate static func decode(_ view: JSONView) throws(JSONDecodingError) -> SinceMatch {
        let text = try view.string()
        guard let match = SinceMatch(rawValue: text) else {
            throw JSONDecodingError(.unrecognized)
        }
        return match
    }
}

/// One request the proxy handled.
package struct ProxyLogEntry: Sendable, Equatable {
    /// Position in the proxy's log; pass the last one plus one as `since` to read only newer entries.
    package let index: Int
    /// The HTTP method.
    package let method: String
    /// The request path.
    package let path: String
    /// The request's query parameters without the access token, so a test can check what a request asked for
    /// (`include=all`, the `from` token of a page).
    package let query: [String: String]
    /// The access token the request carried (its `Authorization: Bearer` header, else its `access_token` query
    /// parameter), `nil` for a request without one, so a test can tell whose credentials reached the server.
    package let accessToken: String?
    /// The request's `Range` header, when it carried one.
    package let range: String?
    /// The request's `If-Range` header, when it carried one.
    package let ifRange: String?
    /// The status the proxy chose for the client; `nil` while it has not chosen one (it is still waiting for the
    /// server, a delay or a hold) and for good when it dropped the connection without one.
    package let status: Int?
    /// Whether the proxy is done with the request, so its status and byte counts are final.
    package let progress: ProxyRequestProgress
    /// Request bytes.
    package let bytesIn: Int
    /// Response bytes.
    package let bytesOut: Int
    /// The kinds of the faults that applied.
    package let faults: [String]
    /// When the request reached the proxy, in seconds since 1970 on the machine's real clock (the proxy's own clock may
    /// be virtual): for reports that time requests, never for a test's decision.
    package let wallStarted: Double?
    /// The real seconds from the request's arrival to the end of its answer; `nil` until the proxy is done with it.
    package let wallSeconds: Double?
}

/// Whether the proxy is done with a logged request.
package enum ProxyRequestProgress: Sendable, Equatable {
    /// The proxy is still handling it: waiting for the server, a delay or a hold, or writing the answer.
    case inFlight
    /// The proxy's handler ended: the answer was written or handed to the connection, or the connection dropped.
    case finished
}

/// What the proxy is holding back right now.
package struct ProxyPending: Sendable, Equatable {
    /// Sleepers on the virtual clock (delays, throttle steps, poll intervals), in milliseconds left.
    package let waitingMilliseconds: [Int]
    /// Names of the held responses; `nil` for a hold registered without a name.
    package let holds: [String?]
    /// Requests swallowed by a black hole so far.
    package let blackHoles: Int
    /// Requests open: received and not yet fully written back, answered or not.
    package let inFlight: Int
    /// Open requests parked on what only the test ends: a sleep on the virtual clock, a hold, a black hole, a freeze.
    /// A request waiting for its server, reading its body or writing its answer is open but not parked.
    package let parked: Int
    /// Open requests whose client closed its connection: the listener still handles each until what holds it ends,
    /// but no client has it in flight any more, so a settle compares a host's exchanges with `inFlight` less these.
    package let abandoned: Int
    /// How far the earliest sleeper on the virtual clock is from now; `nil` when nothing sleeps (always on a real
    /// clock), so a test advances exactly to the next thing that happens.
    package let nextDeadline: Duration?
    /// Whether the listener is frozen.
    package let frozen: ListenerFreeze
    /// `finishedLog` calls the proxy holds until entries they picked finish (its `await_finished` commands still
    /// waiting), so a test can let an entry finish only once the wait for it is registered.
    package let finishing: Int
    /// Requests the listener received since it opened (its log's next index, which a reset of the counters starts
    /// again): a request that arrived and finished between two readings leaves `inFlight` as it was but moves this, so a
    /// settle that compares two readings sees it (`Timeline`).
    package let received: Int
}

/// Where a listener's changes stood at one reading (`FaultProxy.pendingMarked()`): every arrival, park, end, abandon,
/// release or clock step moves it, so `FaultProxy.awaitChange(since:)` waits for the next one after that reading.
package struct ProxyChangeMark: Sendable, Equatable {
    /// The listener's change count.
    package let version: Int
}

/// Whether a listener is frozen (`FaultProxy.freeze()`).
package enum ListenerFreeze: Sendable, Equatable {
    /// Requests go through.
    case serving
    /// Requests park until the thaw.
    case frozen
}

/// One answer a `ProxyFault.record` rule kept.
package struct RecordedResponse: Sendable, Equatable {
    /// The request path.
    package let path: String
    /// The status the client received.
    package let status: Int
    /// The body the client received, as text.
    package let body: String
}
