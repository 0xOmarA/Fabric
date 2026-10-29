package import FabricAPI
package import FabricCore
internal import os

/// Where a call's ICE servers come from; `TurnCredentialCache` in the app, a fixed list in tests.
package protocol IceServerSource: Sendable {
    /// The STUN and TURN servers for a media session being prepared now; empty means host and reflexive
    /// candidates only, and the call proceeds.
    func iceServers() async -> [IceServer]
}

/// The homeserver's TURN credentials, cached in memory (ES 1.6.4, V8; UI role only).
///
/// `/voip/turnServer` is fetched at call setup when the entry is older than half its `ttl`, and when a ring
/// arrives (`ringArrived()`), so answering rarely waits for it. A 404 means the server offers no TURN
/// (`confirmedAbsent`, host and reflexive candidates only), rechecked after 6 hours. Each URI is validated alone
/// and an invalid one is dropped with a `notice` line while the call proceeds with the rest, because one invalid
/// URI makes WebRTC reject the whole configuration. A failed fetch keeps an entry that is still within its
/// `ttl` and otherwise yields no servers; nothing is cached for it, so the next call fetches again. This is an
/// idempotent read with an in-memory cache, not an intent (ES 6.2 F-6). Concurrent callers share one fetch.
///
/// A guest never asks (`TurnRequests.never`, EI 1.36, ES 1.4.7): `/voip/turnServer` is not on `guest_access.md`'s list, so
/// a guest's calls use host and reflexive candidates only and connect on direct paths.
///
/// ```swift
/// let cache = TurnCredentialCache(sender: coordinator, account: account, time: .system)
/// let servers = await cache.iceServers()
/// ```
package actor TurnCredentialCache: IceServerSource {
    /// How long a confirmed absence is trusted.
    package static let absenceRecheck = Duration.seconds(6 * 60 * 60)

    /// The request path.
    private let sender: any RequestSender
    /// The account whose homeserver is asked.
    private let account: AccountKey
    /// The clock entries age on.
    private let clock: OpenedClock
    /// What is cached.
    private var entry: TurnEntry = .empty
    /// Whether a fetch is in flight, and the callers waiting for it.
    private var fetching: FetchProgress = .idle
    /// Whether the account asks for TURN credentials at all.
    private let requests: TurnRequests

    /// A full account's cache for `account`, fetching through `sender`.
    package init(sender: any RequestSender, account: AccountKey, time: TimeSource) {
        self.init(sender: sender, account: account, time: time, requests: .asked)
    }

    /// A cache that asks as `requests` says.
    package init(sender: any RequestSender, account: AccountKey, time: TimeSource, requests: TurnRequests) {
        self.sender = sender
        self.account = account
        clock = OpenedClock.continuous(of: time)
        self.requests = requests
    }

    /// The servers for a call being set up, fetching first when the entry is stale; none for a guest.
    package func iceServers() async -> [IceServer] {
        guard case .asked = requests else {
            return []
        }
        await refreshIfStale()
        return entry.servers(at: clock.now)
    }

    /// Refreshes a stale entry when a ring arrives, so the answer does not wait for the fetch; nothing for a guest.
    package func ringArrived() async {
        guard case .asked = requests else {
            return
        }
        await refreshIfStale()
    }

    /// What the cache holds now.
    package var state: TurnCacheState {
        switch entry {
        case .empty: .empty
        case .fetched(let configuration, _, _): .servers(configuration)
        case .confirmedAbsent: .confirmedAbsent
        }
    }

    /// Fetches when the entry is stale; a caller arriving while a fetch is in flight waits for that fetch
    /// instead of starting another.
    private func refreshIfStale() async {
        guard entry.isStale(at: clock.now) else {
            return
        }
        switch fetching {
        case .inFlight(let waiters):
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
                fetching = .inFlight(waiters + [resumer])
            }
        case .idle:
            fetching = .inFlight([])
            let fetched = await Self.fetch(through: sender, account: account)
            apply(fetched)
            if case .inFlight(let waiters) = fetching {
                waiters.forEach { $0.resume(returning: ()) }
            }
            fetching = .idle
        }
    }

    /// Records a fetch's outcome.
    private func apply(_ fetched: TurnFetch) {
        let now = clock.now
        switch fetched {
        case .servers(let configuration, let ttl):
            entry = .fetched(configuration, at: now, ttl: ttl)
        case .absent:
            entry = .confirmedAbsent(at: now)
        case .failed:
            return
        }
    }

    /// One `/voip/turnServer` request.
    private static func fetch(through sender: any RequestSender, account: AccountKey) async -> TurnFetch {
        let options = ReadOptions(base: SendOptions(priority: .userInitiated, whenOffline: .failImmediately, trace: .random()))
        do {
            let received = try await sender.read(GetTurnServer(), scope: .account(account), options: options)
            let response = received.value
            return .servers(TurnConfiguration(response), ttl: .seconds(max(response.ttl, 0)))
        } catch {
            switch error {
            case .rejected(_, status: 404):
                return .absent
            case .rejected, .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication,
                .interactiveAuthRequired, .protocolViolation, .cancelled, .localFault:
                Log.voip.notice("TURN credentials unavailable; the call uses host and reflexive candidates")
                return .failed
            }
        }
    }
}

/// The validated servers of one `/voip/turnServer` response.
package struct TurnConfiguration: Sendable, Equatable {
    /// STUN URIs without credentials, then TURN URIs with the response's credentials; entries without URIs are
    /// omitted.
    package let servers: [IceServer]
    /// Why each dropped URI was refused, in response order.
    package let dropped: [IceURIRejection]

    /// Validates every URI of `response` alone, logging each dropped one.
    package init(_ response: GetTurnServerResponse) {
        let checked = response.uris.map { text in
            Result { () throws(IceURIRejection) in try IceServerURI(validating: text) }
        }
        let valid = checked.compactMap { try? $0.get() }
        let stun = Self.unique(valid.filter { $0.scheme == .stun || $0.scheme == .stuns })
        let turn = Self.unique(valid.filter { $0.scheme == .turn || $0.scheme == .turns })
        let credential = IceCredential(username: response.username, password: response.password)
        servers =
            (stun.isEmpty ? [] : [IceServer(uris: stun, credential: .none)])
            + (turn.isEmpty ? [] : [IceServer(uris: turn, credential: .turn(credential))])
        dropped = checked.compactMap { result in
            switch result {
            case .success: nil
            case .failure(let rejection): rejection
            }
        }
        for rejection in dropped {
            Log.voip.notice("ICE server URI dropped: \(rejection.name, privacy: .public)")
        }
    }

    /// `uris` without repeats, in order (stripping `transport` from STUN can make two equal).
    private static func unique(_ uris: [IceServerURI]) -> [IceServerURI] {
        uris.reduce(into: [IceServerURI]()) { kept, uri in
            if !kept.contains(uri) {
                kept.append(uri)
            }
        }
    }
}

/// What a TURN cache holds.
package enum TurnCacheState: Sendable, Equatable {
    /// Nothing fetched yet, or the last fetch failed.
    case empty
    /// Validated servers.
    case servers(TurnConfiguration)
    /// The homeserver has no TURN.
    case confirmedAbsent
}

/// The cache entry with the instants its freshness depends on.
private enum TurnEntry: Sendable {
    /// Nothing usable.
    case empty
    /// Fetched at an instant with the response's `ttl`.
    case fetched(TurnConfiguration, at: ClockReading, ttl: Duration)
    /// A 404 at an instant.
    case confirmedAbsent(at: ClockReading)

    /// Whether the entry should be fetched again at `now`: older than half its `ttl`, or an absence older than
    /// 6 hours.
    func isStale(at now: ClockReading) -> Bool {
        switch self {
        case .empty: true
        case .fetched(_, let at, let ttl): at.advanced(by: ttl / 2) <= now
        case .confirmedAbsent(let at): at.advanced(by: TurnCredentialCache.absenceRecheck) <= now
        }
    }

    /// The servers usable at `now`: none once the credentials expired.
    func servers(at now: ClockReading) -> [IceServer] {
        switch self {
        case .fetched(let configuration, let at, let ttl) where now < at.advanced(by: ttl): configuration.servers
        case .empty, .fetched, .confirmedAbsent: []
        }
    }
}

/// Whether a fetch is in flight.
private enum FetchProgress {
    /// No fetch.
    case idle
    /// One fetch, with the callers waiting for it (tracked waits, backbone 3.7).
    case inFlight([TrackedResumer<Void, Never>])
}

/// The outcome of one fetch.
private enum TurnFetch: Sendable {
    /// Servers with the response's `ttl`.
    case servers(TurnConfiguration, ttl: Duration)
    /// 404.
    case absent
    /// Any other failure.
    case failed
}

extension IceURIRejection {
    /// A fixed name for logs.
    var name: String {
        switch self {
        case .unsupportedScheme: "unsupportedScheme"
        case .authorityForm: "authorityForm"
        case .malformedHost: "malformedHost"
        case .invalidPort: "invalidPort"
        case .unsupportedQuery: "unsupportedQuery"
        }
    }
}

/// Whether an account asks for TURN credentials (ES 1.6.4, 1.4.7).
package enum TurnRequests: Sendable, Equatable {
    /// `/voip/turnServer` is read: a full account.
    case asked
    /// Never: a guest, whose calls connect on direct paths only.
    case never
}
