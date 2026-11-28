internal import FabricAPI
internal import FabricCore
internal import FabricStore
internal import Synchronization
internal import os

/// The four steps of the logout journal (EI 1.11), each idempotent and each ending with the registry
/// compare-and-set to the next step. `RegistryJournalRunner` calls `advance` with the consent it rebuilt from the
/// persisted stage.
extension JournalParts {
    /// Runs `step` of `row`'s journal once.
    func advance(_ row: RegisteredAccount, at step: LogoutStep, consent: DestructiveConsent) async -> StepOutcome {
        switch step {
        case .stoppingOwners: await stopOwners(row)
        case .savingServerLogout: await saveServerLogout(row, consent: consent)
        case .wipingLocal: await wipeLocal(row, consent: consent)
        case .serverLogout: await logOutOfServer(row, consent: consent)
        }
    }

    /// `stoppingOwners`: re-posts the signal every owner yields on (`YieldReason.loggingOut`, PN 1.3.2) and moves
    /// on. Nothing waits here for the owners: the wipe's lease does.
    private func stopOwners(_ row: RegisteredAccount) async -> StepOutcome {
        signals.post(.accountsChanged)
        if LogoutCrashPoint.afterOwnersSignalled.stops {
            return .settled(.interrupted(.afterOwnersSignalled))
        }
        return await moveOn(row, from: .stoppingOwners)
    }

    /// `savingServerLogout`: copies what the server logout needs into the pending-logout item and records the
    /// owed logout in the registry, or records that none is possible.
    private func saveServerLogout(_ row: RegisteredAccount, consent: DestructiveConsent) async -> StepOutcome {
        if case .guest = row.access {
            switch await guestServerStep(of: row) {
            case .leaves: break
            case .none: return await recordNoServerStep(row, consent: consent)
            case .notNow(let wait): return .settled(.waiting(wait))
            }
        }
        switch await planner.plan(for: row) {
        case .notNow(let delay):
            return .settled(.waiting(.credentials(delay)))
        case .notPossible(let reason):
            Log.identity.notice("logout: no server logout possible: \(cases: reason)")
            if Self.saysItCouldNotTry(reason) {
                do throws(StoreFailure) {
                    try await logouts.addNotice(row.key, user: row.userId, kind: .couldNotTry)
                } catch {
                    return .settled(.waiting(.pendingRows(error)))
                }
            }
            if case .settled(let progress) = await deletePendingItem(of: row, at: .savingServerLogout, consent: consent) {
                return .settled(progress)
            }
            do throws(StoreFailure) {
                try await logouts.discard(row.key)
            } catch {
                return .settled(.waiting(.pendingRows(error)))
            }
        case .end(let record):
            do throws(LogoutItemFailure) {
                try await custodian.maintainer.savePendingLogout(record, for: row.key)
            } catch {
                return .settled(.waiting(Self.wait(after: error, at: .savingServerLogout)))
            }
            if LogoutCrashPoint.afterPendingItemSaved.stops {
                return .settled(.interrupted(.afterPendingItemSaved))
            }
            do throws(StoreFailure) {
                try await logouts.save(row.key, homeserver: record.homeserver, api: record.authAPI, begun: time.mac.now())
            } catch {
                return .settled(.waiting(.pendingRows(error)))
            }
            if LogoutCrashPoint.afterPendingRowSaved.stops {
                return .settled(.interrupted(.afterPendingRowSaved))
            }
        }
        return await moveOn(row, from: .savingServerLogout)
    }

    /// A guest's journal has a server step only when "Leave conversations" stayed on (EI 1.11): its `pending_guest_leave`
    /// rows, completed with the rooms the stopped store holds as joined or invited that they lack (a join the owner's
    /// last segment committed). A guest never sends `/logout`.
    private func guestServerStep(of row: RegisteredAccount) async -> GuestServerStep {
        let owed: [RoomId]
        do throws(RegistryFailure) {
            owed = try await registry.pendingGuestLeaves(row.key)
        } catch {
            return .notNow(.registry(error))
        }
        guard !owed.isEmpty else {
            return .none
        }
        if let held = try? await GuestStoreReads(paths: paths, profile: .agent).joinedOrInvitedRooms(of: row.key) {
            let missing = held.filter { !owed.contains($0) }
            if !missing.isEmpty {
                do throws(RegistryFailure) {
                    try await registry.addPendingGuestLeaves(row.key, rooms: missing)
                } catch {
                    return .notNow(.registry(error))
                }
            }
        }
        return .leaves
    }

    /// Records that no server step follows (dead credentials, or a guest without leaves) and moves on.
    private func recordNoServerStep(_ row: RegisteredAccount, consent: DestructiveConsent) async -> StepOutcome {
        if case .settled(let progress) = await deletePendingItem(of: row, at: .savingServerLogout, consent: consent) {
            return .settled(progress)
        }
        do throws(StoreFailure) {
            try await logouts.discard(row.key)
        } catch {
            return .settled(.waiting(.pendingRows(error)))
        }
        return await moveOn(row, from: .savingServerLogout)
    }

    /// `wipingLocal`: under the wipe lease, the account's delivered notifications are removed and its directory
    /// leaves its place; then the tombstone, the caches and the sealing-key item are deleted. A lease that finds the
    /// directory gone (another process's journal retired it after the presence check here) re-reads the registry, and
    /// the step then runs on as for a directory already gone.
    private func wipeLocal(_ row: RegisteredAccount, consent: DestructiveConsent) async -> StepOutcome {
        if wipe.directoryPresent(of: row.key) {
            let lease: any WipeLease
            do throws(WipeLeaseFailure) {
                lease = try await leases.acquireForWipe(row.key)
            } catch {
                if error == .alreadyWiped {
                    return .advanced
                }
                return .settled(.waiting(.lease(error)))
            }
            let underLease = await wipeUnderLease(row, consent: consent)
            await lease.release()
            if case .settled = underLease {
                return underLease
            }
        } else if case .interrupted = await notifications.removeDelivered(account: row.key) {
            return .settled(.interrupted(.afterNotificationsRemoved))
        }
        do throws(LocalWipeFailure) {
            try wipe.removeRemains(of: row.key, consent: consent)
        } catch {
            return .settled(.waiting(.wipe(error)))
        }
        if LogoutCrashPoint.afterRemainsRemoved.stops {
            return .settled(.interrupted(.afterRemainsRemoved))
        }
        do throws(CustodyFailure) {
            try await custodian.maintainer.deleteSealingKey(row.key, consent: consent)
        } catch {
            switch error {
            case .unavailable(let reason): return .settled(.waiting(.keychain(.wipingLocal, reason)))
            case .cancelled: return .settled(.waiting(.cancelled))
            case .itemAbsent, .itemMismatched, .duplicateItem, .consentForAnotherSubject:
                return .settled(.waiting(.sealingKey(error)))
            }
        }
        if LogoutCrashPoint.afterSealingKeyDeleted.stops {
            return .settled(.interrupted(.afterSealingKeyDeleted))
        }
        return await moveOn(row, from: .wipingLocal)
    }

    /// The part of the wipe that needs the lease: proof that no owner exists in any process, so no notification
    /// of the account can be presented after the removal and no writer has the store open. Ends `advanced` when
    /// the directory left its place (or another process moved the journal on first).
    private func wipeUnderLease(_ row: RegisteredAccount, consent: DestructiveConsent) async -> StepOutcome {
        do throws(RegistryFailure) {
            guard case .found(let current) = try await registry.account(row.key), current == row else {
                return .advanced
            }
        } catch {
            return .settled(.waiting(.registry(error)))
        }
        await refreshPendingItem(of: row)
        if case .interrupted = await notifications.removeDelivered(account: row.key) {
            return .settled(.interrupted(.afterNotificationsRemoved))
        }
        if LogoutCrashPoint.afterNotificationsRemoved.stops {
            return .settled(.interrupted(.afterNotificationsRemoved))
        }
        do throws(LocalWipeFailure) {
            try wipe.retireDirectory(of: row.key, consent: consent)
        } catch {
            return .settled(.waiting(.wipe(error)))
        }
        if LogoutCrashPoint.afterDirectoryRetired.stops {
            return .settled(.interrupted(.afterDirectoryRetired))
        }
        return .advanced
    }

    /// Re-reads the credentials once no owner exists and rewrites the pending-logout item when they changed: an
    /// owner still finishing a token refresh while `savingServerLogout` read the store commits a newer token
    /// before it releases, and the server logout must end the session with the token that is current.
    private func refreshPendingItem(of row: RegisteredAccount) async {
        guard case .owed = try? await logouts.lookup(row.key), case .end(let record) = await planner.plan(for: row) else {
            return
        }
        guard case .present(let saved) = await custodian.maintainer.readPendingLogout(for: row.key), saved != record else {
            return
        }
        Log.identity.notice("logout: credentials changed after they were saved; the pending-logout item is rewritten")
        do throws(LogoutItemFailure) {
            try await custodian.maintainer.savePendingLogout(record, for: row.key)
        } catch {
            Log.identity.error("logout: the newer credentials could not be saved: \(cases: error)")
        }
    }

    /// `serverLogout`: ends the session on the server from the pending-logout item under the `mustSucceed`
    /// profile, then deletes the item and both registry rows.
    private func logOutOfServer(_ row: RegisteredAccount, consent: DestructiveConsent) async -> StepOutcome {
        let owed: PendingServerLogoutLookup
        do throws(StoreFailure) {
            owed = try await logouts.lookup(row.key)
        } catch {
            return .settled(.waiting(.pendingRows(error)))
        }
        guard case .owed = owed else {
            return await complete(row, result: .notPossible)
        }
        let result: ServerLogoutResult
        switch await custodian.maintainer.readPendingLogout(for: row.key) {
        case .absent:
            return await complete(row, result: .sessionEnded)
        case .malformed:
            Log.identity.fault("logout: the pending-logout item has an unknown layout; nothing is sent")
            result = .notPossible
        case .unavailable(let reason):
            return .settled(.waiting(.keychain(.serverLogout, reason)))
        case .cancelled:
            return .settled(.waiting(.cancelled))
        case .present(let record):
            let ending: SessionEnding =
                switch row.access {
                case .member: await endSession(record, of: row)
                case .guest, .unknown: await leaveRooms(record, of: row)
                }
            switch ending {
            case .ended(let ended): result = ended
            case .stopped(let progress): return .settled(progress)
            }
        }
        if case .settled(let progress) = await deletePendingItem(of: row, at: .serverLogout, consent: consent) {
            return .settled(progress)
        }
        if LogoutCrashPoint.afterPendingItemDeleted.stops {
            return .settled(.interrupted(.afterPendingItemDeleted))
        }
        return await complete(row, result: result)
    }

    /// Sends the server logout until the server ends the session or answers that its token is unknown, waiting out the
    /// central policy's delays between attempts (backbone 4.6, `mustSucceed`: never gives up on transient classes).
    ///
    /// An access token the server answers as merely invalid (`soft_logout`: expired while the Mac was offline, or the
    /// session soft-logged-out) is renewed with the record's refresh token and the logout is sent again at once; the
    /// renewed tokens replace the pending-logout item, so a relaunch ends the session with them. A refusal, of the logout
    /// or of the renewal, and an expired token with nothing to renew it, leave the session listed at the server: the
    /// attempt stays open and is made again after the same growing pause, counted in the owed row across relaunches, so
    /// a session the person removes from another device ends the attempt (its token is then unknown). The first failed
    /// attempt announces itself, so Settings says that the server still lists the session.
    private func endSession(_ saved: PendingLogoutRecord, of row: RegisteredAccount) async -> SessionEnding {
        let request = ServerLogoutRequest(sender: sender)
        let trace = TraceID.random()
        var record = saved
        while true {
            let begun: ServerInstant?
            do throws(StoreFailure) {
                guard case .owed(let owed) = try await logouts.lookup(row.key) else {
                    Log.identity.notice("logout: the server logout is no longer owed (Stop Trying, or another process ended it)")
                    return .ended(.notPossible)
                }
                begun = owed.begun
            } catch {
                return .stopped(.waiting(.pendingRows(error)))
            }
            if let begun, begun.duration(to: time.mac.now()) >= Self.tryingFor {
                Log.identity.fault("logout: thirty days passed without the server ending the session; Fabric stops trying")
                return .ended(.abandoned(.gaveUp))
            }
            let answer = await request.end(record, trace: trace)
            if LogoutCrashPoint.afterServerLogoutAnswered.stops {
                return .stopped(.interrupted(.afterServerLogoutAnswered))
            }
            let failure: AttemptFailure
            switch answer {
            case .ended:
                Log.identity.notice("logout: the server ended the session")
                return .ended(.sessionEnded)
            case .expired:
                switch await request.renew(record.session, at: record.homeserver, options: SendOptions(priority: .userInitiated, trace: trace)) {
                case .renewed(let session):
                    record = PendingLogoutRecord(homeserver: record.homeserver, session: session, identity: record.identity)
                    await keepRenewed(record, of: row)
                    continue
                case .impossible:
                    if case .oauth = record.session {
                        Log.identity.fault("logout: the OAuth session's token expired and this Mac can neither renew nor revoke it")
                        return .ended(.abandoned(.notFromThisMac))
                    }
                    Log.identity.fault("logout: the session's token expired and nothing can renew it; the server still lists the session")
                    failure = .definitive
                case .refused(let status):
                    Log.identity.fault("logout: the server refused to renew the expired token with status \(status, privacy: .public)")
                    failure = .definitive
                case .failed(let renewal):
                    failure = .transient(renewal)
                }
            case .refused(let status):
                Log.identity.fault("logout: the server refused the logout with status \(status, privacy: .public)")
                failure = .definitive
            case .failed(let failed):
                failure = .transient(failed)
            }
            if let stop = await pause(after: failure, of: row, begun: begun, at: record.homeserver) {
                return stop
            }
        }
    }

    /// Writes the renewed `record` over the pending-logout item; a Keychain that cannot take it now leaves the earlier
    /// item, whose refresh token the server may still take (the attempt in hand goes on with `record`).
    private func keepRenewed(_ record: PendingLogoutRecord, of row: RegisteredAccount) async {
        do throws(LogoutItemFailure) {
            try await custodian.maintainer.savePendingLogout(record, for: row.key)
            Log.identity.notice("logout: the expired token was renewed and the renewed tokens were kept")
        } catch {
            Log.identity.error("logout: the renewed tokens could not be kept: \(cases: error)")
        }
    }

    /// Counts the failed attempt in the owed row and waits out its pause; nil when the attempt is to be made again, else
    /// how the drive ends. The first failed attempt posts `accountsChanged`, so a reader of the owed rows (Settings'
    /// notice) reads them again. During the sign-out's first day the pause grows at the `mustSucceed` pace (to five
    /// minutes), and to at most `unreachablePace` while the network is up and only `homeserver` cannot be reached (a
    /// refused or timed-out connection costs nobody anything); after the first day, at the `maintenance` pace (to an
    /// hour); and no pause runs past the thirty days the attempt has from `begun` (now, for a row an older build wrote).
    /// The pause ends early when `homeserver` turns reachable (a request to it answered, or the path came back), so the
    /// next attempt leaves at once (`pauseUnlessReachable`).
    private func pause(
        after failure: AttemptFailure, of row: RegisteredAccount, begun: ServerInstant?, at homeserver: HomeserverURL
    ) async -> SessionEnding? {
        let failureClass: FailureClass
        switch failure {
        case .transient(let failed):
            guard let known = failed.failureClass else {
                return .stopped(.waiting(.cancelled))
            }
            failureClass = known
        case .definitive:
            failureClass = .permanent
        }
        let attempt: RetryAttempt
        do throws(StoreFailure) {
            attempt = try await logouts.recordFailure(row.key, failureClass, now: time.mac.now())
        } catch {
            return .stopped(.waiting(.pendingRows(error)))
        }
        if attempt == .first {
            signals.post(.accountsChanged)
        }
        let now = time.mac.now()
        let elapsed = (begun ?? now).duration(to: now)
        let pace: RetryProfile = elapsed >= Self.firstDay ? .maintenance : .mustSucceed
        var delay: Duration
        switch failure {
        case .definitive:
            delay = RetryPolicy.backoff(profile: pace, attempt: attempt, jitter: jitter.factor)
        case .transient:
            switch Self.delay(after: failureClass, attempt: attempt, jitter: jitter.factor) {
            case .wait(let wait):
                delay = pace == .maintenance ? max(wait, RetryPolicy.backoff(profile: pace, attempt: attempt, jitter: jitter.factor)) : wait
            case .refused:
                Log.identity.fault("logout: the server logout cannot succeed: \(failureClass.name.rawValue, privacy: .public)")
                return .ended(.notPossible)
            }
        }
        if pace == .mustSucceed, case .transient(.connectivity(let connectivity)) = failure, Self.serverOutOfReach(connectivity) {
            delay = min(delay, Self.unreachablePace)
        }
        delay = min(delay, max(.zero, Self.tryingFor - elapsed))
        guard await pauseUnlessReachable(for: delay, homeserver) else {
            return .stopped(.waiting(.cancelled))
        }
        return nil
    }

    /// Waits `delay`, or until `homeserver` turns reachable after the wait began, whichever comes first; false when the
    /// calling task was cancelled.
    private func pauseUnlessReachable(for delay: Duration, _ homeserver: HomeserverURL) async -> Bool {
        let reachability = reachability
        let time = time
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let back = pair.continuation
        let returns = pair.stream
        let ended = await withTrackedTaskGroup(in: .current, of: PauseEnd.self) { group in
            group.addTask("logoutJournal.pause") {
                do {
                    try await OpenedClock.continuous(of: time).sleep(for: delay)
                    return .elapsed
                } catch {
                    return .cancelled
                }
            }
            group.addTask("logoutJournal.reachability") {
                let first = Mutex(true)
                await reachability.follow(homeserver) { reachable in
                    let isFirst = first.withLock { first in
                        defer { first = false }
                        return first
                    }
                    if reachable, !isFirst {
                        _ = back.yield(())
                    }
                }
                return .unfollowed
            }
            group.addTask("logoutJournal.serverBack") {
                for await _ in returns {
                    return .serverBack
                }
                return .unfollowed
            }
            while let end = await group.next() {
                switch end {
                case .elapsed, .serverBack, .cancelled:
                    back.finish()
                    group.cancelAll()
                    return end
                case .unfollowed:
                    continue
                }
            }
            return PauseEnd.cancelled
        }
        if case .serverBack = ended {
            Log.identity.notice("logout: the server can be reached again; the logout is sent again at once")
        }
        return ended != .cancelled
    }

    /// Whether `failure` says the network is up and only the server cannot be reached: a refused or timed-out
    /// connection, or a name that did not resolve. No path waits for the path; a TLS failure does not end by itself.
    private static func serverOutOfReach(_ failure: ConnectivityFailure) -> Bool {
        switch failure {
        case .refused, .connectTimeout, .dns: true
        default: false
        }
    }

    /// A guest's server step (EI 1.11): one leave per `pending_guest_leave` row with the saved token, deleting a row on
    /// 2xx, 403 or 404 and ending the whole step on 401 (nothing can renew a guest's token); transient failures wait out
    /// the central policy's delays as the member's logout does. Never `/logout`.
    private func leaveRooms(_ record: PendingLogoutRecord, of row: RegisteredAccount) async -> SessionEnding {
        let token: AccessToken
        switch record.session {
        case .legacy(let access, _): token = access
        case .oauth(let ending): token = ending.access
        }
        let scope = RequestScope.provisional(ProvisionalCredential(homeserver: record.homeserver, token: token))
        let trace = TraceID.random()
        while true {
            let rooms: [RoomId]
            do throws(RegistryFailure) {
                rooms = try await registry.pendingGuestLeaves(row.key)
            } catch {
                return .stopped(.waiting(.registry(error)))
            }
            guard let room = rooms.first else {
                Log.identity.notice("logout: the removed guest left its rooms")
                return .ended(.sessionEnded)
            }
            do throws(NetworkFailure) {
                _ = try await sender.send(
                    LeaveRoom(roomId: room, request: LeaveRoomRequest()), scope: scope, options: SendOptions(priority: .userInitiated, trace: trace))
            } catch {
                switch error {
                case .rejected(_, status: 403), .rejected(_, status: 404):
                    break
                case .authentication(.tokenRejected), .rejected(_, status: 401):
                    Log.identity.notice("logout: the removed guest's token is dead; its remaining leaves cannot be sent")
                    return .ended(.sessionEnded)
                case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
                    .protocolViolation, .cancelled, .localFault:
                    guard let failureClass = error.failureClass else {
                        return .stopped(.waiting(.cancelled))
                    }
                    let attempt: RetryAttempt
                    do throws(StoreFailure) {
                        attempt = try await logouts.recordFailure(row.key, failureClass, now: time.mac.now())
                    } catch {
                        return .stopped(.waiting(.pendingRows(error)))
                    }
                    switch Self.delay(after: failureClass, attempt: attempt, jitter: jitter.factor) {
                    case .wait(let delay):
                        do {
                            try await OpenedClock.continuous(of: time).sleep(for: delay)
                        } catch {
                            return .stopped(.waiting(.cancelled))
                        }
                        continue
                    case .refused:
                        return .ended(.notPossible)
                    }
                }
            }
            do throws(RegistryFailure) {
                try await registry.removePendingGuestLeave(row.key, room: room)
            } catch {
                return .stopped(.waiting(.registry(error)))
            }
        }
    }

    /// Deletes the pending-logout item; `advanced` when it is gone.
    private func deletePendingItem(of row: RegisteredAccount, at step: LogoutStep, consent: DestructiveConsent) async
        -> StepOutcome
    {
        do throws(LogoutItemFailure) {
            try await custodian.maintainer.deletePendingLogout(for: row.key, consent: consent)
            return .advanced
        } catch {
            return .settled(.waiting(Self.wait(after: error, at: step)))
        }
    }

    /// Removes both registry rows and announces it.
    private func complete(_ row: RegisteredAccount, result: ServerLogoutResult) async -> StepOutcome {
        let completion: JournalCompletion
        do throws(StoreFailure) {
            completion = try await logouts.complete(row.key, expected: row.sequence, notice: result.notice)
        } catch {
            return .settled(.waiting(.pendingRows(error)))
        }
        switch completion {
        case .removed:
            signals.post(.accountsChanged)
            Log.identity.notice("logout complete")
            return .settled(.completed(result))
        case .alreadyGone:
            return .settled(.completed(result))
        case .lostRace:
            return .advanced
        }
    }

    /// The registry compare-and-set from `step` to the next step; a lost race re-reads and re-decides.
    private func moveOn(_ row: RegisteredAccount, from step: LogoutStep) async -> StepOutcome {
        guard case .step(let next) = step.next else {
            return .advanced
        }
        do throws(RegistryFailure) {
            switch try await registry.transition(row.key, from: row.sequence, to: .loggingOut(next)) {
            case .applied, .lostRace: return .advanced
            }
        } catch {
            return .settled(.waiting(.registry(error)))
        }
    }

    /// How long an owed server logout is tried before Fabric stops, destroys its kept tokens and says so: thirty days
    /// from the sign-out.
    static let tryingFor: Duration = .seconds(30 * 24 * 3_600)
    /// The longest pause after a failed attempt while the network is up and the server cannot be reached, during the
    /// sign-out's first day: a server that comes back is reached within it even when nothing else talks to it.
    static let unreachablePace: Duration = .seconds(30)

    /// How long the retries keep the `mustSucceed` pace (pauses up to five minutes) before they slow to an hour.
    static let firstDay: Duration = .seconds(24 * 3_600)

    /// Whether a sign-out that found no server logout possible says so (`couldNotTry`): when the credentials could not
    /// be read (the sealing key missing, no or unreadable credentials row); not for a store retired as another Mac's copy
    /// or a revoked device, whose session this Mac has no part in ending.
    private static func saysItCouldNotTry(_ reason: ServerLogoutImpossibility) -> Bool {
        switch reason {
        case .keyMissing, .noCredentials, .credentialsUnreadable: true
        case .storeRetired: false
        }
    }

    /// The wait a failed pending-item call causes.
    private static func wait(after failure: LogoutItemFailure, at step: LogoutStep) -> JournalWait {
        switch failure {
        case .unavailable(let reason): .keychain(step, reason)
        case .cancelled, .consentForAnotherSubject: .cancelled
        }
    }

    /// What the central policy makes of a failed server logout attempt: transient classes wait (connectivity and
    /// credentials included, with the backoff of their attempt, since the token is the journal's own and no
    /// other component restores the path for it), and the classes a retry cannot change end the attempts.
    private static func delay(after failure: FailureClass, attempt: RetryAttempt, jitter: Jitter) -> RetryWait {
        let backoff = RetryPolicy.backoff(profile: .mustSucceed, attempt: attempt, jitter: jitter)
        switch RetryPolicy.decide(failure, profile: .mustSucceed, attempt: attempt, idempotency: .idempotent, jitter: jitter) {
        case .retry(let delay), .verifyThenRetry(let delay):
            return .wait(delay)
        case .waitForConnectivity, .waitForCredentials, .abandonOwnership:
            return .wait(backoff)
        case .park, .interpretRejection, .failAsLocalFault, .giveUp:
            return .refused
        }
    }
}

/// What one step did.
enum StepOutcome: Sendable {
    /// The registry may now hold another step (or the same one after a lost race): read it again and go on.
    case advanced
    /// The drive ends here.
    case settled(JournalProgress)
}

/// How the attempts at a server logout ended.
private enum SessionEnding: Sendable {
    /// With this result; the item and rows go next.
    case ended(ServerLogoutResult)
    /// The drive stops, the step stays.
    case stopped(JournalProgress)
}

/// Whether a guest's journal has a server step.
private enum GuestServerStep: Sendable {
    /// Leaves are owed.
    case leaves
    /// None: "Leave conversations" was off, or the upgrade was unresolved.
    case none
    /// The rows cannot be read now.
    case notNow(JournalWait)
}

/// Why an attempt at ending the session did not end it.
private enum AttemptFailure: Sendable {
    /// A failure the central policy classifies (connectivity, a 5xx, a lost answer).
    case transient(NetworkFailure)
    /// The server refused the logout or the renewal, or the expired token has nothing to renew it: only a change at the
    /// server (the session removed from another device) ends the attempt, so it is made again after the same pause.
    case definitive
}

/// How a pause after a failed server logout attempt ended.
private enum PauseEnd: Sendable, Equatable {
    /// Its whole delay passed.
    case elapsed
    /// The server turned reachable first.
    case serverBack
    /// The calling task was cancelled.
    case cancelled
    /// The reachability source follows nothing (or stopped); the pause goes on.
    case unfollowed
}

/// What follows a failed server logout attempt.
private enum RetryWait: Sendable {
    /// Try again after this delay.
    case wait(Duration)
    /// No retry can succeed.
    case refused
}
