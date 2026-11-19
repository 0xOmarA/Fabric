internal import FabricAPI
internal import FabricCore
internal import FabricStore
internal import os

/// One refresh from the fenced read to the commit or the session's end (EI 1.10 steps 1 to 5).
extension TokenRefresher {
    /// Runs one refresh for `trigger`, from the fenced read to the commit or the session's end.
    func run(_ trigger: RefreshTrigger) async -> RefreshOutcome {
        await plannedRefresh(trigger)
    }

    /// Step 1 and the start of step 2: a fenced read that either finds a newer generation, finds nothing to
    /// refresh with, or commits `refresh_state = inFlight` and sends.
    private func plannedRefresh(_ trigger: RefreshTrigger) async -> RefreshOutcome {
        let plan: RefreshPlan
        do {
            plan = try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext(time)) {
                txn throws(StoreFailure) -> RefreshPlan in
                guard case .found(let row) = try CredentialsRecord.read(in: txn) else {
                    return .noCredentials
                }
                switch (trigger, row.refresh, row.refreshState) {
                case (.rejected(let generation, _), _, _) where row.generation > generation,
                    (.scheduled(let generation), _, _) where row.generation > generation:
                    return .newerGeneration(row)
                case (.replay, _, .idle), (.replay, _, .refused):
                    return .newerGeneration(row)
                case (_, .notIssued, _):
                    return .noRefreshToken(row)
                case (_, .issued(let token), .idle), (_, .issued(let token), .refused):
                    try CredentialsRecord.markInFlight(in: &txn)
                    return .send(row, token)
                case (_, .issued(let token), .inFlight):
                    return .send(row, token)
                }
            }.value
        } catch {
            return storeFailed(error)
        }
        switch plan {
        case .noCredentials:
            Log.identity.fault("the owner's store holds no credentials; nothing to refresh with")
            return .retryLater(.authentication(.notSignedIn))
        case .newerGeneration(let row):
            record(KnownCredentials(row))
            return .refreshed(row.generation)
        case .noRefreshToken(let row):
            return await rejectedWithoutRefreshToken(row, trigger: trigger)
        case .send(let row, let token):
            record(KnownCredentials(row).markedInFlight())
            return await exchange(row, token: token, trigger: trigger)
        }
    }

    /// The server refused `row`'s refresh token (401 or 403) while its access token still works (EI 1.10): that refresh
    /// token can never succeed, so it is forgotten in the store, where every later owner, app or agent, reads a pair
    /// without one and never sends it; the access token is used while it works, and its first rejection ends the session
    /// as for a pair without a refresh token (softly on `soft_logout`). A network failure or a 5xx is no refusal and
    /// keeps its backoff.
    private func refusedWhileUsable(_ row: CredentialsSnapshot, _ failure: NetworkFailure) async -> RefreshOutcome {
        do {
            _ = try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext(time)) { txn throws(StoreFailure) in
                try CredentialsRecord.forgetRefreshToken(in: &txn)
            }
        } catch {
            Log.identity.error("the refused refresh token could not be forgotten in the store: \(cases: error)")
        }
        record(known.withoutRefreshToken())
        Log.identity.notice("the server refused the refresh token; it is forgotten and the access token is used until it stops working")
        return .retryLater(failure)
    }

    /// A rejected token of a session without a refresh token (a legacy login whose server issued none, EI 1.9):
    /// `soft_logout: true` asks for the same-device re-login; otherwise `whoami` confirms before the device counts
    /// as gone.
    /// A session whose refresh token the server refused (`refresh_state = refused`, whichever owner saw the refusal) ends
    /// as `refreshTokenExpired`, so the sign-in says the server stopped renewing it rather than that it signed it out.
    private func rejectedWithoutRefreshToken(_ row: CredentialsSnapshot, trigger: RefreshTrigger) async -> RefreshOutcome {
        let cause: SoftLogoutCause =
            switch row.refreshState {
            case .refused: .refreshTokenExpired
            case .idle, .inFlight: .serverRequested
            }
        switch trigger {
        case .rejected(_, .soft):
            return await end(.softLoggedOut(cause))
        case .rejected(_, .hard):
            return await confirm(row, evidence: .hardLogout, softCause: cause, failure: .authentication(.notSignedIn))
        case .scheduled, .replay:
            return .refreshed(row.generation)
        }
    }

    /// Steps 2 to 5: sends the refresh, resends an answer lost after sending at once with the same refresh
    /// token (at most `maximumResends` times), then commits, ends or reports the transient failure.
    private func exchange(_ row: CredentialsSnapshot, token: RefreshToken, trigger: RefreshTrigger) async -> RefreshOutcome {
        if case .fail = CrashPoint("account.afterRefreshMarkedInFlight").reach() {
            return .retryLater(.cancelled)
        }
        return await exchange(row, token: token, trigger: trigger, resends: 0)
    }

    /// One send of the refresh and what its answer leads to.
    private func exchange(_ row: CredentialsSnapshot, token: RefreshToken, trigger: RefreshTrigger, resends: Int) async -> RefreshOutcome {
        switch await send(token, api: row.api) {
        case .success(let tokens):
            if case .fail = CrashPoint("account.afterTokenResponseBeforeCommit").reach() {
                return .retryLater(.cancelled)
            }
            return await commit(tokens, after: row)
        case .failure(let failure):
            switch Self.verdict(on: failure) {
            case .resend where resends < Self.maximumResends:
                Log.identity.notice("refresh answer lost after sending; resending the same refresh token")
                return await exchange(row, token: token, trigger: trigger, resends: resends + 1)
            case .resend, .transient:
                return .retryLater(failure)
            case .softEnd:
                guard case .rejected = trigger else {
                    return await refusedWhileUsable(row, failure)
                }
                return await end(.softLoggedOut(.refreshTokenExpired))
            case .confirm where softSignal == .seen(row.generation):
                return await end(.softLoggedOut(.refreshTokenExpired))
            case .confirm(let evidence):
                return await confirm(row, evidence: evidence, softCause: .refreshTokenExpired, failure: failure)
            }
        }
    }

    /// Sends the refresh grant of `api` with `token` and returns the pair, issued at the account clock's reading once
    /// the answer's `Date` was taken into it (`IssuedTokens.issued(onAccountClock:)`): the schedule and `phase()` then
    /// read one clock, so a server whose clock was set back cannot hand out tokens the account's clock already shows due.
    private func send(_ token: RefreshToken, api: CredentialAPI) async -> Result<IssuedTokens, NetworkFailure> {
        let options = SendOptions(priority: .userInitiated, trace: .random())
        do throws(NetworkFailure) {
            switch api {
            case .legacy:
                let received = try await sender.send(
                    Refresh(request: RefreshRequest(refreshToken: token)), scope: .account(account), options: options)
                estimate.observe(received.serverDate)
                return .success(IssuedTokens(refresh: received.value, issuedAt: received.serverDate).issued(onAccountClock: estimate.now))
            case .oauth(let session):
                let request = OAuthTokenRequest(clientId: session.clientId, grant: .refreshToken(token))
                let received = try await sender.send(
                    OAuthToken(endpoint: session.tokenEndpoint, request: request), scope: .account(account), options: options)
                estimate.observe(received.serverDate)
                return .success(IssuedTokens(oauth: received.value, issuedAt: received.serverDate).issued(onAccountClock: estimate.now))
            }
        } catch {
            return .failure(error)
        }
    }

    /// Step 3: one fenced, power-safe transaction stores both tokens, the next generation, `refresh_state =
    /// idle` and the schedule; only then is the new generation returned for use.
    private func commit(_ tokens: IssuedTokens, after row: CredentialsSnapshot) async -> RefreshOutcome {
        let next: CredentialGeneration
        do {
            next = try row.generation.next()
        } catch {
            Log.identity.fault("credential generation exhausted")
            return .retryLater(.localFault(.unclassifiedTransportOutcome))
        }
        let schedule = TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt)
        do {
            _ = try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext(time)) {
                txn throws(StoreFailure) in
                try CredentialsRecord.rotate(
                    to: tokens, keeping: row.refresh, generation: next, api: row.api, schedule: schedule, in: &txn)
            }
        } catch {
            return storeFailed(error)
        }
        record(
            KnownCredentials(
                generation: next, tokens: tokens, schedule: schedule, keeping: RefreshCapability(row.refresh)))
        Log.identity.notice("credentials refreshed to generation \(next.value, privacy: .public)")
        return .refreshed(next)
    }

    /// Step 5's confirmation: the refresh token was refused, so `whoami` with the current access token decides.
    /// A 200 means the server contradicted itself (transient, `fault`); `M_UNKNOWN_TOKEN` ends the session as
    /// its `soft_logout` flag says; anything else is transient and ends nothing (C58).
    private func confirm(
        _ row: CredentialsSnapshot, evidence: RevocationEvidence, softCause: SoftLogoutCause, failure: NetworkFailure
    ) async -> RefreshOutcome {
        let homeserver: HomeserverURL
        do throws(RegistryFailure) {
            guard case .found(let registered) = try await registry.account(account) else {
                return .retryLater(failure)
            }
            homeserver = registered.homeserver
        } catch {
            return .retryLater(failure)
        }
        do throws(NetworkFailure) {
            let received = try await sender.read(
                GetTokenOwner(), scope: .provisional(ProvisionalCredential(homeserver: homeserver, token: row.access)),
                options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: .random())))
            estimate.observe(received.serverDate)
            return await refusedWhileUsable(row, failure)
        } catch {
            switch error {
            case .rejected(.unknownToken(.soft), _), .authentication(.tokenRejected(_, .soft)):
                return await end(.softLoggedOut(softCause))
            case .rejected(.unknownToken(.hard), _), .authentication(.tokenRejected(_, .hard)):
                return await end(.deviceRevoked(evidence))
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                .rejected, .protocolViolation, .cancelled, .localFault:
                return .retryLater(error)
            }
        }
    }

    /// Records a definitive end: the registry moves the account from `active` to the end's stage, and every
    /// later call answers the same end without a request. Nothing in the store is written or deleted. While the store
    /// holds a `guest_upgrade` row, every definitive end is `softLoggedOut(.upgradeInterrupted)`, never a retirement: the
    /// server may have replaced the guest's token with the upgraded account's, which only the app's upgrade journal can
    /// tell (EI 1.10 step 5, 1.36), and a retired row would never be owned again.
    func end(_ requested: SessionEnd) async -> RefreshOutcome {
        let end: SessionEnd
        switch await upgradeJournal() {
        case .found?:
            Log.identity.notice("a guest upgrade is in flight: the rejected token interrupts the upgrade instead of ending the session")
            end = .softLoggedOut(.upgradeInterrupted)
        case .none?:
            end = requested
        case nil:
            // The journal could not be read: a guest's may hold an upgrade in flight, and a retirement could never be
            // undone, so a guest's session ends softly as an interrupted upgrade, which signing in again resolves.
            end = await isGuest() ? .softLoggedOut(.upgradeInterrupted) : requested
        }
        standing = .ended(end)
        Log.identity.notice("the server ended the session definitively")
        await recordInRegistry(end, attemptsLeft: Self.registryAttempts)
        return .ended(end)
    }

    /// The upgrade journal as the owner's writer reads it; nil when the read failed.
    private func upgradeJournal() async -> GuestUpgradeLookup? {
        do {
            return try await writer.write(.job(Self.jobName, TraceID.random()), context: Self.commitContext(time)) { txn throws(StoreFailure) in
                try GuestUpgradeRecord.read(in: txn)
            }.value
        } catch {
            Log.identity.error("the upgrade journal could not be read: \(cases: error)")
            return nil
        }
    }

    /// Whether the registry row is a guest's; a guest too when the row cannot be read, since only a guest's end can be
    /// an interrupted upgrade and a softer end loses nothing.
    private func isGuest() async -> Bool {
        do throws(RegistryFailure) {
            guard case .found(let row) = try await registry.account(account) else {
                return false
            }
            return row.access == .guest
        } catch {
            return true
        }
    }

    /// Moves the registry row from `active` to `end`'s stage, re-reading after a lost race. A row that is no
    /// longer `active` already shows a decision (another process's, or the user's) and is left alone. A registry that
    /// cannot be read or written is tried again after 2 s, 4 s, 8 s and so on, capped at 600 s, while the session stays
    /// ended this way: until the row says so, the window shows the account as fine while nothing syncs or sends, and no
    /// "Sign in again" appears before a relaunch.
    private func recordInRegistry(_ end: SessionEnd, attemptsLeft: Int, failures: Int = 0) async {
        guard attemptsLeft > 0 else {
            return
        }
        do throws(RegistryFailure) {
            guard case .found(let row) = try await registry.account(account), case .active = row.stage else {
                return
            }
            switch try await registry.transition(account, from: row.sequence, to: end.stage) {
            case .applied: return
            case .lostRace: await recordInRegistry(end, attemptsLeft: attemptsLeft - 1, failures: failures)
            }
        } catch {
            Log.identity.error("could not record the session's end in the registry: \(cases: error)")
            retryRecord(end, afterFailures: min(failures + 1, 30))
        }
    }

    /// Records `end` again once the backoff of `failures` registry failures in a row has passed on the process's clock.
    private func retryRecord(_ end: SessionEnd, afterFailures failures: Int) {
        let delay = RetryPolicy.backoff(profile: .bestEffort, attempt: (try? RetryAttempt(failures)) ?? .first, jitter: .none)
        let clock = clock
        registryRetry?.cancel()
        registryRetry = time.activity.root("refresher.recordEnd") { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: delay)
            } catch {
                return
            }
            await self?.recordAgain(end, failures: failures)
        }
    }

    /// The backoff passed: records `end` again while the session is still ended this way.
    private func recordAgain(_ end: SessionEnd, failures: Int) async {
        registryRetry = nil
        guard case .ended(let current) = standing, current == end else {
            return
        }
        await recordInRegistry(end, attemptsLeft: Self.registryAttempts, failures: failures)
    }

    /// The outcome of a failed store transaction: a fenced writer means another process owns the account and
    /// refreshes for it; any other storage failure is reported as Fabric's own fault and retried later.
    private func storeFailed(_ failure: StoreFailure) -> RefreshOutcome {
        switch failure {
        case .fenced:
            activity = .closed
            return .ownershipLost
        case .io, .busy, .corruptProjection, .diskFull, .corrupt, .schemaTooNew, .positionMoved, .corruptRow, .constraint,
            .projectionOrder, .sealingKeyUnavailable:
            Log.identity.fault("credentials transaction failed: \(cases: failure)")
            return .retryLater(.localFault(.unclassifiedTransportOutcome))
        }
    }

    /// What a failed refresh request means (EI 1.10 steps 4 and 5).
    private static func verdict(on failure: NetworkFailure) -> RefreshVerdict {
        switch failure {
        case .outcomeUnknown, .protocolViolation:
            .resend
        case .rejected(.unknownToken(.soft), _), .authentication(.tokenRejected(_, .soft)):
            .softEnd
        case .rejected(.unknownToken(.hard), _), .authentication(.tokenRejected(_, .hard)):
            .confirm(.hardLogout)
        case .authentication(.refreshRejected), .rejected(.oauth, _), .rejected(.forbidden, _):
            .confirm(.invalidGrant)
        case .connectivity, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected, .cancelled,
            .localFault:
            .transient
        }
    }

    /// How often an answer lost after sending is resent at once before the refresh reports it as transient and
    /// leaves `inFlight` for the next attempt.
    private static let maximumResends = 2

    /// How often a lost registry race is retried.
    private static let registryAttempts = 3

}

/// What the fenced read decided.
private enum RefreshPlan: Sendable {
    /// The store holds no credentials.
    case noCredentials
    /// The stored generation is newer than the rejected one, or nothing is in flight to replay.
    case newerGeneration(CredentialsSnapshot)
    /// The session has no refresh token.
    case noRefreshToken(CredentialsSnapshot)
    /// `inFlight` is committed: send the refresh with this token.
    case send(CredentialsSnapshot, RefreshToken)
}

/// What one failed refresh request leads to.
private enum RefreshVerdict: Sendable {
    /// The answer may have been lost after the server rotated: resend the same token.
    case resend
    /// Transient: the session is unchanged.
    case transient
    /// `M_UNKNOWN_TOKEN` with `soft_logout: true` on the refresh itself.
    case softEnd
    /// The refresh token was refused: `whoami` confirms before the device counts as gone.
    case confirm(RevocationEvidence)
}
