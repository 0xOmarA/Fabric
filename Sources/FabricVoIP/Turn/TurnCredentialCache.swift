package import FabricAPI
package import FabricCore
internal import os

/// Where a call's ICE servers come from; `TurnCredentialCache` in the app, a fixed list in tests.
package protocol IceServerSource: Sendable {
    /// The STUN and TURN servers for a media session being prepared now; empty means host and reflexive
    /// candidates only, and the call proceeds.
    func iceServers() async -> [IceServer]
    /// How long until the servers held now should be fetched again (half their life; zero or less when they are due
    /// already), so a call fetches fresh ones before they run out; nil when nothing held runs out. A duration, not an
    /// instant: each opened clock counts from its own opening.
    func untilRefresh() async -> Duration?
    /// Starts fetching new servers when the held ones are due, without waiting for the answer.
    func prefetch() async
}

extension IceServerSource {
    /// Nothing held runs out.
    package func untilRefresh() async -> Duration? { nil }
    /// Nothing to fetch.
    package func prefetch() async {}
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
/// The fetch runs as a task of its own, and nobody waits for it without a bound: a ring only starts it, and a call being
/// set up waits for it at most `setupPatience`, then goes on with what the entry holds (none when it is empty) while the
/// fetch goes on for the calls after it. The fetch can wait far longer than a call can: the app's requests carry the
/// account's token only once the app has taken the account over from the agent, which at launch can take until the
/// agent's next commit or the yield's escalation, and a locked keychain holds it for as long as it stays locked. Without
/// the bound a call ringing at launch and answered then sat in "answering" with its answer unsent until the invite ran
/// out.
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
    /// How long a call being set up waits for a fetch before it goes on without the credentials it brings: far longer
    /// than one request to the homeserver takes, short enough that a person who answered is not left waiting.
    package static let setupPatience = Duration.seconds(3)

    /// The request path.
    private let sender: any RequestSender
    /// The account whose homeserver is asked.
    private let account: AccountKey
    /// The clock entries age on.
    private let clock: OpenedClock
    /// The tasks the fetches and the waits run as.
    private let activity: Activity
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
        activity = time.activity
        self.requests = requests
    }

    /// The servers for a call being set up: a stale entry is fetched first, waited for at most `setupPatience`; none for a
    /// guest.
    package func iceServers() async -> [IceServer] {
        guard case .asked = requests else {
            return []
        }
        if startFetchIfStale() {
            await waitForFetch(atMost: Self.setupPatience)
        }
        return entry.servers(at: clock.now)
    }

    /// Starts fetching a stale entry when a ring arrives, so the answer does not wait for the fetch; returns at once, and
    /// nothing for a guest.
    package func ringArrived() async {
        await prefetch()
    }

    /// Starts a fetch when the entry is stale, without waiting for it; nothing for a guest.
    package func prefetch() async {
        guard case .asked = requests else {
            return
        }
        _ = startFetchIfStale()
    }

    /// How long until half the life of the fetched credentials, when they are due again; nil while nothing is held, or
    /// the server offers no TURN, or for a guest.
    package func untilRefresh() async -> Duration? {
        guard case .asked = requests, case .fetched(_, let at, let ttl) = entry, ttl > .zero else {
            return nil
        }
        return clock.now.duration(to: at.advanced(by: ttl / 2))
    }

    /// What the cache holds now.
    package var state: TurnCacheState {
        switch entry {
        case .empty: .empty
        case .fetched(let configuration, _, _): .servers(configuration)
        case .confirmedAbsent: .confirmedAbsent
        }
    }

    /// Starts a fetch when the entry is stale and none is in flight; whether a fetch is in flight now.
    private func startFetchIfStale() -> Bool {
        if case .inFlight = fetching {
            return true
        }
        guard entry.isStale(at: clock.now) else {
            return false
        }
        fetching = .inFlight([])
        let sender = sender
        let account = account
        activity.root("voip.turnFetch") { [weak self] in
            let fetched = await Self.fetch(through: sender, account: account)
            await self?.finish(fetched)
        }
        return true
    }

    /// Waits for the fetch in flight, at most `patience` on the cache's clock.
    private func waitForFetch(atMost patience: Duration) async {
        let clock = clock
        await withTrackedTaskGroup(in: activity, of: Void.self) { group in
            group.addTask("voip.turnFetch.wait") { await self.joinFetch() }
            group.addTask("voip.turnFetch.patience") { try? await clock.sleep(for: patience) }
            _ = await group.next()
            group.cancelAll()
        }
        if case .inFlight = fetching {
            Log.voip.notice("TURN credentials not fetched within the call setup's patience; the call goes on without them")
        }
    }

    /// Returns when the fetch in flight has finished, at once when none is, or when the caller is cancelled.
    private func joinFetch() async {
        guard case .inFlight = fetching else {
            return
        }
        await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
            if case .inFlight(let waiters) = fetching {
                fetching = .inFlight(waiters + [resumer])
            } else {
                resumer.resume(returning: ())
            }
        }
    }

    /// Records a fetch's outcome and wakes the callers waiting for it.
    private func finish(_ fetched: TurnFetch) {
        apply(fetched)
        if case .inFlight(let waiters) = fetching {
            waiters.forEach { $0.resume(returning: ()) }
        }
        fetching = .idle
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
