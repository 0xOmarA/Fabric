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
///    confirmation, or `softLoggedOut` without one when a rejection of the same generation said `soft_logout:
///    true`); transport failures, 5xx and HTML answers never do (C58).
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
    let clock: OpenedClock
    /// The process's clocks: the `now` of the refresher's transactions (backbone 3.7).
    let time: TimeSource
    /// What the store's row holds, as last read or committed by this refresher (the only writer of the row
    /// while it owns the account, backbone 3.5).
    var known: KnownCredentials
    /// Whether a refresh runs.
    var activity = RefreshActivity.idle
    /// Whether the server ended the session.
    var standing: SessionStanding
    /// The registry record of the session's end waiting out its backoff after the registry failed to take it; nil while
    /// none waits.
    var registryRetry: Task<Void, Never>?

    /// Whether a record of the session's end waits to be tried again (tests).
    package var registryRecordPending: Bool {
        registryRetry != nil
    }
    /// The newest generation a rejection reported with `soft_logout: true`. tuwunel answers an expired access
    /// token softly once and then forgets the token, so of several requests rejected together only the first
    /// sees the soft answer, and a `whoami` confirmation afterwards is answered hard although the device still
    /// exists. A refusal of the refresh token after a soft rejection of the same generation therefore ends the
    /// session as `softLoggedOut` without a confirmation: the re-authentication's continuity check still retires
    /// a device the server really dropped (EI 1.11).
    var softSignal = SoftSignal.none
    /// The generation the last refusal led to (`refresh(after:reported:)`) and how many such generations in a row the
    /// server refused before accepting a request with one: the next refresh after such a refusal waits a growing pace
    /// (`refusalPace(_:)`), so refused requests and refreshes never loop at the speed of the network. Fabric never ends a
    /// session on its own reading of a refusal: only the server's answer to a refresh or to `whoami` does.
    var reactive = ReactiveRefresh.none
    /// The pause after a refresh that failed transiently (`RefreshPace`): until it ends, a refresh of any trigger answers
    /// the failure again without a request, so neither the timer, nor the requests that find their token expired, nor
    /// their rejections ask a failing server faster than the growing pace; the stored token is used meanwhile.
    var pace = RefreshPace.clear
    /// Schedule changes, for the proactive timer.
    private let scheduleUpdates = Broadcast<TokenSchedule>()
    /// Notified each time a caller joins the refresh in flight instead of starting one (`callersJoined()`).
    package nonisolated let joinChanges = WakeSignal()

    /// Reads the account's `credentials` row through `writer` (a fenced read) and its registry stage, and builds
    /// the refresher over them. A soft-logged-out or revoked account starts ended, so a new owner never replays
    /// a refresh token the server already refused. Fails when the store cannot be read or holds no credentials.
    package static func start(
        writer: FencedWriter, account: AccountKey, registry: AccountRegistry, sender: any RequestSender,
        estimate: ServerClockEstimate, time: TimeSource
    ) async throws(RefresherStartFailure) -> TokenRefresher {
        let lookup: CredentialsLookup
        do {
            lookup = try await writer.write(.job(jobName, TraceID.random()), context: commitContext(time)) {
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
            clock: .continuous(of: time), time: time, known: KnownCredentials(snapshot),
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
    ///
    /// A server that refuses the token a refusal just led to, before any request with it was accepted, may refuse every
    /// fresh token (a proxy that strips the credentials), or may not know it yet (a worker behind on replication), or the
    /// rejection may be one Fabric took for that token by mistake. Fabric cannot tell these apart, and none of them is the
    /// server ending the session, so the session never ends here: the next refresh waits `refusalPace(_:)`, growing with
    /// each such refusal in a row (2 s, 4 s, … up to 300 s), and every request that waits for it is held, not failed. Once a
    /// resend with it was accepted (`accepted(_:)`), a rejection is an expiry and is refreshed at once. A proactive refresh
    /// in between changes nothing: its token, refused before any request was accepted, counts as the next in the row, so a
    /// server that refuses every token is never asked faster than the pace however the tokens were obtained.
    package func refresh(after rejected: CredentialGeneration, reported: SoftLogout = .hard) async -> RefreshOutcome {
        if known.generation > rejected {
            return .refreshed(known.generation)
        }
        if case .soft = reported {
            softSignal = .seen(rejected)
        }
        let refusedInARow: Int
        switch reactive {
        case .committed(let generation, let earlier) where rejected >= generation: refusedInARow = earlier + 1
        case .committed, .none: refusedInARow = 0
        }
        if refusedInARow > 0 {
            Log.identity.notice("the token a refused request led to was refused too; the next refresh waits a growing pace")
        }
        let outcome = await singleFlight(.rejected(rejected, reported), waiting: Self.refusalPace(refusedInARow))
        if case .refreshed(let generation) = outcome, generation > rejected {
            reactive = .committed(generation, refusedInARow: refusedInARow)
        }
        return outcome
    }

    /// How long the refresh after the `refusedInARow`th refusal in a row of a token a refusal led to waits: none for the
    /// first refusal of a token, then 2 s doubling to the `mustSucceed` cap of 300 s.
    package static func refusalPace(_ refusedInARow: Int) -> Duration {
        guard refusedInARow > 0, let attempt = try? RetryAttempt(refusedInARow) else {
            return .zero
        }
        return RetryPolicy.backoff(profile: .mustSucceed, attempt: attempt, jitter: .none)
    }

    /// A request with `generation` was accepted after a resend: if a refusal led to it, a later rejection is an
    /// expiry and is refreshed as any other.
    func refusalLedTokenAccepted(_ generation: CredentialGeneration) {
        if case .committed(let reactiveGeneration, _) = reactive, generation >= reactiveGeneration {
            reactive = .none
        }
    }

    /// Refreshes the stored token before a request carries it when the account's clock shows it past its whole lifetime
    /// (EI 1.10): a request with it is certain to be rejected, so after a wake, a clock that moved, or a refresh that
    /// came late, the refresh is the first request and every request joins it instead of spending a rejection.
    /// `generation` is what the caller read; anything else is answered `.usable` and the caller reads again.
    package func refreshIfExpired(_ generation: CredentialGeneration) async -> ExpiryCheck {
        guard generation == known.generation, case .expired = phase() else {
            return .usable
        }
        return .attempted(await singleFlight(.scheduled(generation)))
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
        case (.inFlight, .notRefreshable), (.idle, .notRefreshable), (.refused, _):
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

    /// How long the pause after a transiently failed refresh still lasts (`pace`).
    package func pauseRemaining() -> PauseLeft {
        guard case .until(let end, _, _) = pace, clock.now < end else {
            return .none
        }
        return .lasts(clock.now.duration(to: end))
    }

    /// Where the stored token stands on the account's clock (the server's `Date`, or the Mac's standing in while the
    /// server tells none). A pair without a refresh token, of a session the server ended or of a lease that closed, is
    /// never due, so the timer never asks for a refresh that cannot happen. A scheduled pair while that clock tells no time yet is due, so it is refreshed once at the
    /// first quiet moment rather than at its first rejection: the first segment's answer sets the clock before the timer
    /// may act on that, so only a process whose clock can tell no time at all (one built without a Mac clock) gets there
    /// (EI 1.10).
    package func phase() -> TokenPhase {
        guard case .refreshable = known.refresh, case .open = standing else {
            return .unscheduled
        }
        if case .closed = activity {
            return .unscheduled
        }
        guard case .scheduled(let schedule) = known.schedule else {
            return .unscheduled
        }
        guard case .known(let now) = estimate.now else {
            return dueWhileRefreshable()
        }
        switch schedule.phase(at: now) {
        case .notYetDue(let remaining): return .notYetDue(remaining: remaining)
        case .due: return .due
        case .expired: return .expired
        }
    }

    /// Due when the stored pair has a refresh token and the session is open; never due otherwise.
    private func dueWhileRefreshable() -> TokenPhase {
        guard case .refreshable = known.refresh, case .open = standing else {
            return .unscheduled
        }
        return .due
    }

    /// How many callers wait on the refresh in flight, beside the one running it; none while no refresh runs. A test reads
    /// it with `joinChanges` to know every concurrent caller joined the flight before it lets the flight end.
    package func callersJoined() -> Int {
        guard case .refreshing(let flight) = activity else {
            return 0
        }
        return flight.parked
    }

    /// Schedule changes from now on: a new pair's schedule after each commit.
    package nonisolated func scheduleChanges() -> TrackedStream<TokenSchedule> {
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
        let finish: InFlightFinish =
            switch await clock.wait(for: limit, or: flight.ended, since: RefreshFlight.running) {
            case .signalled, .cancelled: .settled
            case .deadline: .abandoned
            }
        if case .abandoned = finish {
            flight.abort.notify()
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
        _ = try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext(time)) {
            txn throws(StoreFailure) in
            try CredentialsRecord.rotate(
                to: tokens, keeping: .notIssued, generation: next, api: api, schedule: schedule, in: &txn)
        }
        record(KnownCredentials(generation: next, tokens: tokens, schedule: schedule))
        standing = .open
        reactive = .none
        pace = .clear
        return next
    }

    /// Stores the pair a guest's upgrade obtained (EI 1.36 step 4 and the recovery's same-device sign-in): the next
    /// generation with access `access`, `refresh_state = idle`, its schedule, and the upgrade journal changed as `journal`
    /// says, in one fenced transaction, so the credentials become a member's before the registry does. The session is open
    /// again from here on.
    package func adoptUpgrade(
        _ tokens: IssuedTokens, api: CredentialAPI, access: TokenAccess, journal: GuestUpgradeJournalChange
    ) async throws(StoreFailure) -> CredentialGeneration {
        let next: CredentialGeneration
        do {
            next = try known.generation.next()
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "credential generation exhausted"))
        }
        let schedule = TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt)
        _ = try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext(time)) {
            txn throws(StoreFailure) in
            try CredentialsRecord.rotate(to: tokens, keeping: .notIssued, generation: next, api: api, schedule: schedule, in: &txn)
            try CredentialsRecord.setAccess(access, in: &txn)
            switch journal {
            case .write(let step): try GuestUpgradeRecord.write(step, in: &txn)
            case .delete: try GuestUpgradeRecord.delete(in: &txn)
            }
        }
        record(KnownCredentials(generation: next, tokens: tokens, schedule: schedule))
        standing = .open
        reactive = .none
        pace = .clear
        return next
    }

    /// Runs `trigger` as the account's one refresh, or joins the one already running. A joiner whose leader was
    /// cancelled (its caller went away) and that is itself still wanted starts the refresh again. A refresh that starts
    /// waits `waiting` on the refresher's clock first, inside the flight, so every caller that joins waits with it; while
    /// the pause after a transient failure lasts (`pace`), nothing is sent and the failure is answered again.
    func singleFlight(_ trigger: RefreshTrigger, waiting: Duration = .zero) async -> RefreshOutcome {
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
            return await singleFlight(trigger, waiting: waiting)
        case .idle:
            if case .until(let end, _, let failure) = pace, clock.now < end {
                return .retryLater(failure)
            }
            let flight = RefreshFlight(joined: joinChanges)
            activity = .refreshing(flight)
            let clock = clock
            let outcome = await abortable(flight) {
                if waiting > .zero {
                    do {
                        try await clock.sleep(for: waiting)
                    } catch {
                        return .retryLater(.cancelled)
                    }
                }
                return await self.run(trigger)
            }
            if case .refreshing(let current) = activity, current === flight {
                activity = .idle
            }
            pace = pace.after(outcome, at: clock.now)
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
        return await withTrackedTaskGroup(in: time.activity, of: RefreshOutcome?.self) { group in
            group.addTask("refresh.run") { await body() }
            group.addTask("refresh.abort") {
                await abort.wait(since: RefreshFlight.running)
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

    /// The ambient values of the refresher's transactions, on the process's continuous clock (backbone 3.7): every
    /// transaction begins at its current reading, so a refresh committed after the process clock jumped begins at the
    /// jumped instant. The transactions are bookkeeping no projection reads, so the context is checked here.
    package static func commitContext(_ time: TimeSource) -> CommitContext {
        let now = time.continuousNow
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
        estimate: ServerClockEstimate, clock: OpenedClock, time: TimeSource, known: KnownCredentials, standing: SessionStanding
    ) {
        self.writer = writer
        self.account = account
        self.registry = registry
        self.sender = sender
        self.estimate = estimate
        self.clock = clock
        self.time = time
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

    /// A request resent with `generation` after a rejection was accepted (`refusalLedTokenAccepted(_:)`).
    package nonisolated func accepted(_ generation: CredentialGeneration) async {
        await refusalLedTokenAccepted(generation)
    }
}
