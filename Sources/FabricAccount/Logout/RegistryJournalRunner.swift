internal import FabricAPI
package import FabricCore
package import FabricStore
internal import os

/// Runs the logout journal of EI 1.11 from the registry, in the app and in the agent (PN 1.2.4, backbone 4.1).
///
/// The journal is the account row's `loggingOut(step)` stage: `stoppingOwners`, `savingServerLogout`,
/// `wipingLocal`, `serverLogout`, then the row's removal. Only the app's confirmation dialog enters it
/// (`beginLogout`, with the user's `DestructiveConsent`); from then on either process runs whichever step the
/// row holds, each step's effect is idempotent, and each step ends with the registry compare-and-set to the next
/// one. A kill anywhere therefore resumes the same step at the next pass of either process, and a process that
/// loses a compare-and-set re-reads the row and re-decides. Local completion never waits for the network: the
/// server logout runs last, from the pending-logout Keychain item, under the `mustSucceed` retry profile.
///
/// The consent that the destructive calls need is rebuilt here from the persisted `loggingOut` stage, which
/// only the confirmation dialog can enter; this file is on `scripts/consent-allowlist.txt` for that one
/// construction (lint L5). The wipe takes the account's lease from this process's own `OwnershipCoordinator`
/// through `WipeLeaseProvider`, never by opening `owner.lock`, and under it removes the delivered notifications
/// through `NotificationWiping` before the account directory leaves its place (attacks R2-INTEGRITY-13,
/// R3-NOTIFICATIONS-10).
///
/// ```swift
/// let journal = RegistryJournalRunner(parts: JournalParts(registry: registry, logouts: logouts, ...))
/// try await journal.beginLogout(account, consent: consent)     // app: the confirmation dialog
/// group.addTask { await journal.run() }                         // both roles: resume on every signal
/// ```
package actor RegistryJournalRunner {
    /// Everything the journal reads and writes.
    private let parts: JournalParts
    /// The accounts a drive is running for in this process.
    private var driving: Set<AccountKey> = []
    /// The drives in a row that ended waiting on a step a retry can clear, per account: the attempt number of the
    /// wake each next one arms. A drive that ends any other way clears its account's count.
    private var waits: [AccountKey: RetryAttempt] = [:]

    /// A journal over `parts`.
    package init(parts: JournalParts) {
        self.parts = parts
    }

    /// Enters the journal for `account` with the user's confirmation (app only, EI 1.8): the registry moves the
    /// account to `loggingOut(.stoppingOwners)`, whose `accountsChanged` makes every owner yield. An account
    /// already logging out is returned as it is.
    package func beginLogout(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure)
        -> RegisteredAccount
    {
        guard consent.subject == .account(account) else {
            throw .consentForAnotherSubject
        }
        while true {
            let row: RegisteredAccount
            do throws(RegistryFailure) {
                guard case .found(let found) = try await parts.registry.account(account) else {
                    throw .accountNotFound(account)
                }
                row = found
            } catch {
                throw .registry(error)
            }
            switch row.stage {
            case .loggingOut:
                return row
            case .creating, .unknown:
                throw .notSignedIn(row.stage)
            case .active, .softLoggedOut, .retired:
                break
            }
            do throws(RegistryFailure) {
                switch try await parts.registry.transition(account, from: row.sequence, to: .loggingOut(.stoppingOwners)) {
                case .applied(let entered):
                    Log.identity.notice("logout confirmed; journal entered")
                    return entered
                case .lostRace:
                    continue
                }
            } catch {
                throw .registry(error)
            }
        }
    }

    /// Enters a guest's journal (app only, EI 1.11, 1.36): as `beginLogout`, with one `pending_guest_leave` row per room
    /// of `leaves` in the same compare-and-set, the leaves the guest's `serverLogout` sends after the wipe ("Leave
    /// conversations"); no rows means no server step. The steps are stored under the guest codes, which an older build
    /// never advances.
    package func beginGuestLogout(_ account: AccountKey, consent: DestructiveConsent, leaves: [RoomId]) async throws(LogoutStartFailure)
        -> RegisteredAccount
    {
        guard consent.subject == .account(account) else {
            throw .consentForAnotherSubject
        }
        while true {
            let row: RegisteredAccount
            do throws(RegistryFailure) {
                guard case .found(let found) = try await parts.registry.account(account) else {
                    throw .accountNotFound(account)
                }
                row = found
            } catch {
                throw .registry(error)
            }
            switch row.stage {
            case .loggingOut:
                return row
            case .creating, .unknown:
                throw .notSignedIn(row.stage)
            case .active, .softLoggedOut, .retired:
                break
            }
            do throws(RegistryFailure) {
                switch try await parts.registry.beginGuestLogout(account, from: row.sequence, leaves: leaves) {
                case .applied(let entered):
                    Log.identity.notice("a guest's removal confirmed; journal entered with \(leaves.count, privacy: .public) leaves")
                    return entered
                case .lostRace:
                    continue
                }
            } catch {
                throw .registry(error)
            }
        }
    }

    /// Runs one account's journal as far as it can go now: to its completion, or to the step that has to wait
    /// (an unavailable keychain, a lease not obtainable yet, a cancelled task).
    package func resume(_ account: AccountKey) async -> JournalProgress {
        while true {
            let row: RegisteredAccount
            do throws(RegistryFailure) {
                guard case .found(let found) = try await parts.registry.account(account) else {
                    return .accountGone
                }
                row = found
            } catch {
                return .waiting(.registry(error))
            }
            guard case .loggingOut(let step) = row.stage, let consent = Self.consent(for: row) else {
                return .notLoggingOut(row.stage)
            }
            switch await parts.advance(row, at: step, consent: consent) {
            case .advanced:
                continue
            case .settled(let progress):
                return progress
            }
        }
    }

    /// The person pressed Stop Trying on a sign-out whose server logout keeps failing (H-4): the kept tokens are
    /// destroyed at once (the pending-logout item, with the consent the persisted stage records), and the journal ends
    /// with the "could not end" notice in the same transaction that removes its rows. A drive of either process waiting
    /// out its pause finds the logout no longer owed and sends nothing more.
    package func stopTrying(_ account: AccountKey) async -> StopTryingOutcome {
        let row: RegisteredAccount
        do throws(RegistryFailure) {
            guard case .found(let found) = try await parts.registry.account(account) else {
                return .notTrying
            }
            row = found
        } catch {
            return .notNow(.registry(error))
        }
        guard case .loggingOut(.serverLogout) = row.stage, let consent = Self.consent(for: row) else {
            return .notTrying
        }
        do throws(LogoutItemFailure) {
            try await parts.custodian.maintainer.deletePendingLogout(for: account, consent: consent)
        } catch {
            return .notNow(.keychain(.serverLogout, Self.unavailability(of: error)))
        }
        do throws(StoreFailure) {
            switch try await parts.logouts.complete(account, expected: row.sequence, notice: .gaveUp) {
            case .removed:
                parts.signals.post(.accountsChanged)
                Log.identity.notice("the person stopped the server logout; its tokens are destroyed")
                return .stopped
            case .alreadyGone:
                return .notTrying
            case .lostRace:
                return .notNow(.cancelled)
            }
        } catch {
            return .notNow(.pendingRows(error))
        }
    }

    /// The person dismissed the notice of `account`'s server sign-out.
    package func dismissNotice(_ account: AccountKey) async throws(StoreFailure) {
        try await parts.logouts.dismissNotice(account)
        parts.signals.post(.accountsChanged)
    }

    /// The unavailability a failed pending-item call reports.
    private static func unavailability(of failure: LogoutItemFailure) -> Unavailability {
        switch failure {
        case .unavailable(let reason): reason
        case .cancelled, .consentForAnotherSubject: .interactionRequired
        }
    }

    /// Resumes every logging-out account of the registry once and reports how each ended.
    package func pass() async -> [AccountKey: JournalProgress] {
        let accounts: [RegisteredAccount]
        do throws(RegistryFailure) {
            accounts = try await parts.registry.accounts()
        } catch {
            Log.identity.error("logout journal pass: registry unreadable: \(cases: error)")
            return [:]
        }
        var outcomes: [AccountKey: JournalProgress] = [:]
        for account in accounts where Self.isLoggingOut(account.stage) {
            outcomes[account.key] = await resume(account.key)
        }
        return outcomes
    }

    /// Resumes the journal now and after every registry change another process announces, every late Keychain
    /// answer, and the end of the pause a drive that had to wait arms, until the calling task is cancelled. Each
    /// account is driven by one child task at a time, so a server logout waiting out its backoff never holds up another
    /// account's wipe. A drive that ended waiting on a step a retry can clear (a busy registry or store, a file that
    /// could not be removed, a lease not yet given, the Keychain) wakes the journal again after the `mustSucceed`
    /// profile's growing pause for that account's run of such waits, so the step is tried again without a relaunch or
    /// an unrelated change.
    package func run() async {
        let wakeups = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let wakeup = wakeups.continuation
        let signals = parts.signals.incoming()
        let lateAnswers = parts.custodian.lateAnswers()
        await withTrackedDiscardingTaskGroup(in: parts.time.activity) { group in
            group.addTask("logoutJournal.signals") {
                for await signal in signals where signal == .accountsChanged {
                    wakeup.yield(())
                }
            }
            group.addTask("logoutJournal.lateAnswers") {
                for await _ in lateAnswers {
                    wakeup.yield(())
                }
            }
            wakeup.yield(())
            for await _ in wakeups.stream {
                for account in await claimAccountsToDrive() {
                    group.addTask("logoutJournal.drive") {
                        let progress = await self.resume(account)
                        guard let pause = await self.release(account, after: progress) else {
                            return
                        }
                        do {
                            try await OpenedClock.continuous(of: self.parts.time).sleep(for: pause)
                        } catch {
                            return
                        }
                        wakeup.yield(())
                    }
                }
            }
        }
    }

    /// The logging-out accounts no drive is running for yet, now marked as driven.
    private func claimAccountsToDrive() async -> [AccountKey] {
        let accounts: [RegisteredAccount]
        do throws(RegistryFailure) {
            accounts = try await parts.registry.accounts()
        } catch {
            return []
        }
        let claimed = accounts.filter { Self.isLoggingOut($0.stage) && !driving.contains($0.key) }.map(\.key)
        driving.formUnion(claimed)
        return claimed
    }

    /// Ends the drive of `account`, and returns the pause after which the journal wakes again when the drive waits on a
    /// step a retry can clear: the `mustSucceed` backoff of this account's run of such waits.
    private func release(_ account: AccountKey, after progress: JournalProgress) -> Duration? {
        driving.remove(account)
        guard case .waiting(let wait) = progress, wait.clearsOnRetry else {
            waits[account] = nil
            if case .waiting(let wait) = progress {
                Log.identity.notice("logout journal waits: \(wait.caseName, privacy: .public)")
            }
            return nil
        }
        let attempt = waits[account] ?? .first
        waits[account] = attempt.next
        let pause = RetryPolicy.backoff(profile: .mustSucceed, attempt: attempt, jitter: parts.jitter.factor)
        Log.identity.notice("logout journal waits: \(wait.caseName, privacy: .public); tried again in \(pause, privacy: .public)")
        return pause
    }

    /// The consent the user gave when they confirmed the logout, rebuilt from the persisted stage: only the
    /// confirmation dialog can move an account into `loggingOut` (EI 1.8, 1.11), so the stage is the record of
    /// that confirmation. Any other stage gives none.
    private static func consent(for row: RegisteredAccount) -> DestructiveConsent? {
        guard case .loggingOut = row.stage else {
            return nil
        }
        return DestructiveConsent(confirming: .account(row.key))
    }

    /// Whether `stage` is a journal step.
    private static func isLoggingOut(_ stage: AccountStage) -> Bool {
        if case .loggingOut = stage {
            return true
        }
        return false
    }
}

/// What a journal resumption reached.
package enum JournalProgress: Sendable, Equatable {
    /// The journal finished and the account's rows are gone.
    case completed(ServerLogoutResult)
    /// The registry holds no row for the account: nothing to resume (a finished journal, or a reinstall).
    case accountGone
    /// The account is not logging out.
    case notLoggingOut(AccountStage)
    /// The current step has to wait; the next pass resumes it.
    case waiting(JournalWait)
    /// A debug crash point stopped the drive, as a kill would (backbone 11, DC 20.3).
    case interrupted(LogoutCrashPoint)
}

/// How the server side of a finished journal ended.
package enum ServerLogoutResult: Sendable, Equatable {
    /// The server ended the session (or answered that its token is unknown: the device is gone).
    case sessionEnded
    /// No server logout was possible: no credentials could be read, the pending-logout item was unreadable, the central
    /// policy found that no retry can succeed, or the person stopped it (Stop Trying) while this drive waited.
    case notPossible
    /// Fabric stopped trying with the session still listed, and says so until the notice is dismissed: thirty days
    /// passed (`gaveUp`), or the session cannot be ended from this Mac (`notFromThisMac`).
    case abandoned(SignOutNoticeKind)

    /// The notice the completion records.
    var notice: SignOutNoticeKind? {
        switch self {
        case .sessionEnded, .notPossible: nil
        case .abandoned(let kind): kind
        }
    }
}

/// Why a step waits.
package enum JournalWait: Sendable, Equatable {
    /// The registry could not be read or written.
    case registry(RegistryFailure)
    /// The `pending_server_logout` rows could not be read or written.
    case pendingRows(StoreFailure)
    /// The credentials cannot be read now (`savingServerLogout`).
    case credentials(ServerLogoutDelay)
    /// A Keychain call of this step cannot be answered now (`-25244` in the agent leaves the step to the app).
    case keychain(LogoutStep, Unavailability)
    /// The wipe lease could not be obtained.
    case lease(WipeLeaseFailure)
    /// The sealing-key item's deletion failed in a way that is not an unavailable keychain.
    case sealingKey(CustodyFailure)
    /// A file deletion failed.
    case wipe(LocalWipeFailure)
    /// The calling task was cancelled.
    case cancelled

    /// Whether trying the step again can get past the wait by itself: every wait but a cancelled task, which ends the
    /// drive because the process is stopping it.
    var clearsOnRetry: Bool {
        switch self {
        case .registry, .pendingRows, .credentials, .keychain, .lease, .sealingKey, .wipe: true
        case .cancelled: false
        }
    }

    /// The case name for logs.
    var caseName: String {
        switch self {
        case .registry: "registry"
        case .pendingRows: "pendingRows"
        case .credentials: "credentials"
        case .keychain: "keychain"
        case .lease: "lease"
        case .sealingKey: "sealingKey"
        case .wipe: "wipe"
        case .cancelled: "cancelled"
        }
    }
}

/// Why the journal could not be entered.
package enum LogoutStartFailure: Error, Sendable, Equatable {
    /// The consent names something other than this account.
    case consentForAnotherSubject
    /// The account is still being created, or in a stage this build does not know.
    case notSignedIn(AccountStage)
    /// The registry refused or failed (an agent cannot enter the journal: `forbidden`).
    case registry(RegistryFailure)
}

/// What Stop Trying did.
package enum StopTryingOutcome: Sendable, Equatable {
    /// The tokens are destroyed and the journal ended with its notice.
    case stopped
    /// The account is not trying any more (its journal ended meanwhile, or it is at another step).
    case notTrying
    /// Nothing could be done now; the attempt stays as it was.
    case notNow(JournalWait)
}
