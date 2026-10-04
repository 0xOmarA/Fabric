package import FabricAPI
package import FabricCore
package import FabricStore
internal import os

/// The owner-only token refresher of one account (EI 1.10, ES 1.4.4; C57, C58, attacks R1-IC-14, R1-B11,
/// R1-P12, R2-PERFORMANCE-06).
///
/// It exists only with the account's `FencedWriter` (backbone 3.4), so only the owner refreshes and two
/// processes can never spend one refresh token. One refresh is in flight per account: every caller that
/// arrives while one runs gets its outcome. The sequence:
///
/// 1. A fenced read of `credentials`: a generation newer than the rejected one is returned at once, without a
///    request.
/// 2. `refresh_state = inFlight` is committed before the request leaves; the request (`POST /refresh`, or the
///    persisted OAuth session's token endpoint with the refresh grant) passes the coordinator's stable-path
///    hold, so it is never the first packet into a re-associating network. An answer lost after sending is
///    retried at once with the same refresh token.
/// 3. A new pair is committed in one transaction with `generation + 1`, `refresh_state = idle` and its schedule
///    on the homeserver clock, before anything uses it.
/// 4. Definitive answers end the session (`softLoggedOut`, or `retired(.deviceRevoked)` after a `whoami`
///    confirmation); transport failures, 5xx and HTML answers never do (C58).
///
/// The next owner after a kill, a crash or a yield that left `refresh_state = inFlight` replays the same
/// refresh token as its very first request (`prepareForRequests()`), inside the server's reuse grace. A yield
/// waits up to 5 s for a refresh in flight (`finishInFlight(within:)`).
///
/// ```swift
/// let refresher = try await TokenRefresher.start(
///     writer: writer, account: key, registry: registry, sender: coordinator, estimate: estimate, time: .system)
/// await credentials.attach(key, readers: readers, route: .owner(refresher))
/// _ = await refresher.prepareForRequests()   // before sync and before any intent
/// ```
package actor TokenRefresher {
    /// The account whose tokens this refresher rotates.
    package nonisolated let account: AccountKey
    /// The account store's writer: proof of ownership.
    let writer: FencedWriter
    /// The registry, for the stage a definitive answer moves the account to.
    let registry: AccountRegistry
    /// The coordinator.
    let sender: any RequestSender
    /// This process's estimate of the homeserver clock.
    let estimate: ServerClockEstimate
    /// The continuous clock the yield's wait is measured on.
    let clock: ElapsedClock
    /// What the store's row holds, as last read or committed by this refresher (the only writer of the row
    /// while it owns the account, backbone 3.5).
    var known: KnownCredentials
    /// Whether a refresh runs.
    var activity = RefreshActivity.idle
    /// Whether the server ended the session.
    var standing: SessionStanding
    /// The newest generation a rejection reported with `soft_logout: true`. tuwunel answers an expired access
    /// token softly once and then forgets the token, so of several requests rejected together only the first
    /// sees the soft answer, and a `whoami` confirmation afterwards is answered hard although the device still
    /// exists. A refusal of the refresh token after a soft rejection of the same generation therefore ends the
    /// session as `softLoggedOut` without a confirmation: the re-authentication's continuity check still retires
    /// a device the server really dropped (EI 1.11).
    var softSignal = SoftSignal.none
    /// Schedule changes, for the proactive timer.
    private let scheduleUpdates = Broadcast<TokenSchedule>()

    /// Reads the account's `credentials` row through `writer` (a fenced read) and its registry stage, and builds
    /// the refresher over them. A soft-logged-out or revoked account starts ended, so a new owner never replays
    /// a refresh token the server already refused. Fails when the store cannot be read or holds no credentials.
    package static func start(
        writer: FencedWriter, account: AccountKey, registry: AccountRegistry, sender: any RequestSender,
        estimate: ServerClockEstimate, time: TimeSource
    ) async throws(RefresherStartFailure) -> TokenRefresher {
        let lookup: CredentialsLookup
        do {
            lookup = try await writer.write(.job(jobName, TraceID.random()), context: commitContext()) {
                txn throws(StoreFailure) -> CredentialsLookup in
                try CredentialsRecord.read(in: txn)
            }.value
        } catch {
            throw .store(error)
        }
        guard case .found(let snapshot) = lookup else {
            throw .noCredentials
        }
        return TokenRefresher(
            writer: writer, account: account, registry: registry, sender: sender, estimate: estimate,
            clock: ElapsedClock(time.continuous), known: KnownCredentials(snapshot),
            standing: await standing(of: account, in: registry))
    }

    /// The generation of the stored pair.
    package var generation: CredentialGeneration { known.generation }

    /// The persisted schedule of the stored pair.
    package var schedule: TokenSchedule { known.schedule }

    /// Whether a refresh request with the stored refresh token may have reached the server.
    package var refreshState: RefreshState { known.refreshState }

    /// Re-reads, refreshes once if `rejected` is still the stored generation, commits the new pair and returns
    /// it (EI 1.10). `reported` is the rejection's `soft_logout` flag: it decides the outcome for a session
    /// without a refresh token, and a soft rejection of the stored generation is remembered, so a refresh token
    /// refused afterwards ends the session softly (see `softSignal`).
    package func refresh(after rejected: CredentialGeneration, reported: SoftLogout = .hard) async -> RefreshOutcome {
        if known.generation > rejected {
            return .refreshed(known.generation)
        }
        if case .soft = reported {
            softSignal = .seen(rejected)
        }
        return await singleFlight(.rejected(rejected, reported))
    }

    /// What the owner does before its first request of a lease or of a wake (EI 1.10): replays a refresh that
    /// may have reached the server (`refresh_state = inFlight`), or refreshes a token the homeserver-clock
    /// estimate shows already expired, so no request is spent on a certain rejection. Both requests pass the
    /// stable-path hold.
    package func prepareForRequests() async -> RefreshPreparation {
        if case .ended(let end) = standing {
            return .attempted(.ended(end))
        }
        switch (known.refreshState, known.refresh) {
        case (.inFlight, .refreshable):
            return .attempted(await singleFlight(.replay))
        case (.idle, .refreshable):
            guard case .expired = phase() else {
                return .unchanged
            }
            return .attempted(await singleFlight(.scheduled(known.generation)))
        case (.inFlight, .notRefreshable), (.idle, .notRefreshable):
            return .unchanged
        }
    }

    /// The proactive refresh (EI 1.10): refreshes when the estimate shows the stored token past half its
    /// lifetime. The caller (`ProactiveRefreshTimer`) has already chosen a quiet moment.
    package func refreshIfDue() async -> ProactiveAttempt {
        switch (known.refresh, phase()) {
        case (.refreshable, .due), (.refreshable, .expired):
            return .attempted(await singleFlight(.scheduled(known.generation)))
        case (.notRefreshable, _), (.refreshable, .notYetDue), (.refreshable, .unscheduled):
            return .notDue
        }
    }

    /// Where the stored token stands on this process's estimate of the homeserver clock.
    package func phase() -> TokenPhase {
        guard case .scheduled(let schedule) = known.schedule else {
            return .unscheduled
        }
        guard case .known(let now) = estimate.now else {
            return .unscheduled
        }
        switch schedule.phase(at: now) {
        case .notYetDue(let remaining): return .notYetDue(remaining: remaining)
        case .due: return .due
        case .expired: return .expired
        }
    }

    /// Schedule changes from now on: a new pair's schedule after each commit.
    package nonisolated func scheduleChanges() -> AsyncStream<TokenSchedule> {
        scheduleUpdates.subscribe()
    }

    /// Lets a refresh in flight commit, waiting at most `limit` (5 s on a yield, backbone 3.3), then closes the
    /// refresher: every later call answers `ownershipLost`. A refresh still running at the limit is aborted; its
    /// `inFlight` marker stays committed, so the next owner replays it.
    package func finishInFlight(within limit: Duration) async -> InFlightFinish {
        let running = activity
        activity = .closed
        guard case .refreshing(let flight) = running else {
            return .nothingInFlight
        }
        let clock = clock
        let deadline = clock.now.advanced(by: limit)
        let finish = await withTaskGroup(of: InFlightFinish.self) { group in
            group.addTask {
                _ = await flight.outcome()
                return .settled
            }
            group.addTask {
                do {
                    try await clock.sleep(until: deadline)
                    return .abandoned
                } catch {
                    return .settled
                }
            }
            let first = await group.next() ?? .settled
            if case .abandoned = first {
                flight.abort.notify()
            }
            group.cancelAll()
            return first
        }
        _ = await flight.outcome()
        return finish
    }

    /// Stores the pair a same-device re-authentication obtained after its continuity check passed (EI 1.11):
    /// the next generation, `refresh_state = idle`, its schedule. The session is open again from here on.
    package func adopt(_ tokens: IssuedTokens, api: CredentialAPI) async throws(StoreFailure) -> CredentialGeneration {
        let next: CredentialGeneration
        do {
            next = try known.generation.next()
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "credential generation exhausted"))
        }
        let schedule = TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt)
        _ = try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext()) {
            txn throws(StoreFailure) in
            try CredentialsRecord.rotate(
                to: tokens, keeping: .notIssued, generation: next, api: api, schedule: schedule, in: &txn)
        }
        record(KnownCredentials(generation: next, tokens: tokens, schedule: schedule))
        standing = .open
        return next
    }

    /// Runs `trigger` as the account's one refresh, or joins the one already running. A joiner whose leader was
    /// cancelled (its caller went away) and that is itself still wanted starts the refresh again.
    func singleFlight(_ trigger: RefreshTrigger) async -> RefreshOutcome {
        if case .ended(let end) = standing {
            return .ended(end)
        }
        switch activity {
        case .closed:
            return .ownershipLost
        case .refreshing(let flight):
            let outcome = await flight.outcome()
            guard case .retryLater(.cancelled) = outcome, !Task.isCancelled else {
                return outcome
            }
            return await singleFlight(trigger)
        case .idle:
            let flight = RefreshFlight()
            activity = .refreshing(flight)
            let outcome = await abortable(flight) { await self.run(trigger) }
            if case .refreshing(let current) = activity, current === flight {
                activity = .idle
            }
            flight.finish(outcome)
            return outcome
        }
    }

    /// Runs `body` until it ends or `flight` is aborted; an aborted refresh is cancelled and reported as
    /// cancelled.
    private func abortable(
        _ flight: RefreshFlight, _ body: @escaping @Sendable () async -> RefreshOutcome
    ) async -> RefreshOutcome {
        let abort = flight.abort
        return await withTaskGroup(of: RefreshOutcome?.self) { group in
            group.addTask { await body() }
            group.addTask {
                await abort.wait(since: 0)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .retryLater(.cancelled)
        }
    }

    /// Takes what the row holds into the cache and tells the timer about a new generation's schedule; marking
    /// the stored pair in flight announces nothing.
    func record(_ credentials: KnownCredentials) {
        let renewed = credentials.generation != known.generation
        known = credentials
        if renewed {
            scheduleUpdates.send(credentials.schedule)
        }
    }

    /// The commit job's name.
    static let jobName = JobName("account.refreshCredentials")

    /// The ambient values of the refresher's transactions, which no projection reads.
    static func commitContext() -> CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The standing a new owner starts with: ended when the registry already shows the server's definitive
    /// answer, open otherwise (a registry that cannot be read ends nothing).
    private static func standing(of account: AccountKey, in registry: AccountRegistry) async -> SessionStanding {
        do throws(RegistryFailure) {
            guard case .found(let row) = try await registry.account(account) else {
                return .open
            }
            switch row.stage {
            case .softLoggedOut(let cause): return .ended(.softLoggedOut(cause))
            case .retired(.deviceRevoked(let evidence)): return .ended(.deviceRevoked(evidence))
            case .creating, .active, .retired, .loggingOut, .unknown: return .open
            }
        } catch {
            return .open
        }
    }

    /// A refresher over an already read row.
    private init(
        writer: FencedWriter, account: AccountKey, registry: AccountRegistry, sender: any RequestSender,
        estimate: ServerClockEstimate, clock: ElapsedClock, known: KnownCredentials, standing: SessionStanding
    ) {
        self.writer = writer
        self.account = account
        self.registry = registry
        self.sender = sender
        self.estimate = estimate
        self.clock = clock
        self.known = known
        self.standing = standing
    }
}

/// The refresher as `CredentialStore` sees it (owner route, EI 1.10).
extension TokenRefresher: CredentialRefreshing {
    /// Refreshes after `rejection` and tells the coordinator what to do with the rejected request.
    package nonisolated func refresh(after rejection: TokenRejection) async -> CredentialRecovery {
        await refresh(after: rejection.generation, reported: rejection.softLogout).recovery
    }
}

/// What the cache knows about the stored row.
struct KnownCredentials: Sendable {
    /// The stored generation.
    let generation: CredentialGeneration
    /// Whether the stored pair has a refresh token.
    let refresh: RefreshCapability
    /// The stored refresh state.
    let refreshState: RefreshState
    /// The stored schedule.
    let schedule: TokenSchedule

    /// The cache of a read row.
    init(_ snapshot: CredentialsSnapshot) {
        generation = snapshot.generation
        refresh = RefreshCapability(snapshot.refresh)
        refreshState = snapshot.refreshState
        schedule = snapshot.schedule
    }

    /// The cache after committing `tokens` at `generation`, idle; an answer without a refresh token keeps the
    /// capability of the token it was refreshed with (an OAuth answer may omit an unchanged one).
    init(generation: CredentialGeneration, tokens: IssuedTokens, schedule: TokenSchedule, keeping: RefreshCapability = .notRefreshable) {
        self.generation = generation
        switch tokens.refresh {
        case .issued: refresh = .refreshable
        case .notIssued: refresh = keeping
        }
        refreshState = .idle
        self.schedule = schedule
    }

    /// The same cache with `refresh_state = inFlight` committed.
    func markedInFlight() -> KnownCredentials {
        KnownCredentials(generation: generation, refresh: refresh, refreshState: .inFlight, schedule: schedule)
    }

    /// A cache of its parts.
    private init(generation: CredentialGeneration, refresh: RefreshCapability, refreshState: RefreshState, schedule: TokenSchedule) {
        self.generation = generation
        self.refresh = refresh
        self.refreshState = refreshState
        self.schedule = schedule
    }
}

/// Whether the stored pair can be refreshed.
enum RefreshCapability: Sendable, Equatable {
    /// It has a refresh token.
    case refreshable
    /// It has none (a legacy password login): it is re-authenticated, never refreshed.
    case notRefreshable

    /// The capability of a stored grant.
    init(_ grant: RefreshTokenGrant) {
        switch grant {
        case .issued: self = .refreshable
        case .notIssued: self = .notRefreshable
        }
    }
}

/// What started a refresh.
enum RefreshTrigger: Sendable {
    /// A request with this generation was rejected with this `soft_logout` flag.
    case rejected(CredentialGeneration, SoftLogout)
    /// The schedule says this generation is due or expired.
    case scheduled(CredentialGeneration)
    /// The stored `refresh_state = inFlight` is replayed by a new owner.
    case replay
}

/// Whether the refresher is refreshing.
enum RefreshActivity: Sendable {
    /// No refresh runs.
    case idle
    /// This refresh runs; callers join it.
    case refreshing(RefreshFlight)
    /// The owner is yielding: the refresher answers `ownershipLost`.
    case closed
}

/// Whether a rejection reported a soft logout.
enum SoftSignal: Sendable, Equatable {
    /// None for any generation this refresher saw.
    case none
    /// A rejection of this generation did.
    case seen(CredentialGeneration)
}

/// Whether the server ended the session while this refresher owned it.
enum SessionStanding: Sendable {
    /// The session is usable or merely needs a refresh.
    case open
    /// The server ended it; every later call answers the same end without a request.
    case ended(SessionEnd)
}
