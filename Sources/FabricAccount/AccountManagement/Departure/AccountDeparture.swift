package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// An account operation after whose success this device's session no longer exists on the server: deactivation
/// (`account.deactivate`) and signing out everywhere (`account.logoutAll`). Only these may precede the logout
/// journal in `AccountDeparture`.
package protocol SessionEndingOperation: AccountOperation {}

/// Runs one account operation as an intent of the account's owner to its end, asking the user through `responder`
/// each time it parks for user-interactive authentication. FabricAppRole's `OwnerOperations` is the production
/// runner; tests run the engine over a store of their own.
package protocol AccountOperationRunner: Sendable {
    /// Runs `operation` to its end.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd
}

/// Enters the logout journal with the user's consent (EI 1.11): the process's `RegistryJournalRunner`.
package protocol LogoutJournalEntry: Sendable {
    /// Moves `account` to `loggingOut(.stoppingOwners)` and answers the stage the registry now holds (an account
    /// already logging out keeps its step).
    func enterJournal(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure) -> AccountStage
}

/// The journal enters itself.
extension RegistryJournalRunner: LogoutJournalEntry {
    /// `beginLogout`, answering the row's stage.
    package func enterJournal(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure) -> AccountStage {
        try await beginLogout(account, consent: consent).stage
    }
}

/// An operation that ends this device's session on the server, followed by the logout journal (EI 3.1: deactivation
/// "followed by the logout journal", `logout_all` "offered in account settings with consent").
///
/// The user's one confirmation covers both: the dialog shows what deactivating or signing out everywhere does to
/// this Mac (its local data goes, as at sign-out) and builds the `DestructiveConsent`. The consent is checked before
/// anything is sent, so a consent for another subject never deactivates an account it cannot wipe, and nothing is
/// sent for an account whose session already ended. The operation runs as its intent in the account's owner (UIA
/// through the sheet); when it succeeded the account enters the journal, whose steps then run in either process.
///
/// The success itself may never be recorded (EI 1.34): the server's 2xx kills the token the request carried, so an
/// owner that yields, or a store the coordinator retires on the dead token, between the response and the recording
/// transaction leaves the intent pending, and its resend in the next owner finds the token dead and parks
/// `signedOut`. So while the operation runs, the departure also watches the registry: the server destroying this
/// device (`retired(.deviceRevoked)`) or the account entering the journal counts as the departure having happened,
/// whether the runner is still waiting or ended without a recorded success. From the intent's commit on its request
/// may leave from either process and its answer may be lost, so a request that took effect cannot be told from one
/// that did not; this Mac's session is gone either way, which is what the consent was for. Any other end of the
/// session (a retirement for another reason, a removal) leaves the account to the retired-session sheet, and an
/// operation that failed, was cancelled or parks for something else while the session still exists changes nothing
/// local; the settings show why. The journal accepts a retired account, and its server logout finds the token ended.
///
/// ```swift
/// let departure = AccountDeparture(account: account, runner: operations, journal: process.journal, session: watch)
/// switch await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet) {
/// case .journalEntered: close()
/// case .stayed(let end): show(end)
/// case .refused, .journalNotEntered: showFault()
/// }
/// ```
package struct AccountDeparture: Sendable {
    /// The account that departs.
    private let account: AccountKey
    /// Runs the operation in the account's owner.
    private let runner: any AccountOperationRunner
    /// The logout journal.
    private let journal: any LogoutJournalEntry
    /// Whether this device's session still exists.
    private let session: any SessionWatch

    /// The departure of `account`, running its operation through `runner`, watching its session through `session` and
    /// entering `journal`.
    package init(account: AccountKey, runner: any AccountOperationRunner, journal: any LogoutJournalEntry, session: any SessionWatch) {
        self.account = account
        self.runner = runner
        self.journal = journal
        self.session = session
    }

    /// Runs `operation` with the user's `consent`, answering its authentication through `responder`, and enters
    /// the logout journal once it succeeded or the server ended this device's session while it ran.
    package func depart<Operation: SessionEndingOperation>(
        _ operation: Operation, consent: DestructiveConsent, responder: any UIAResponder
    ) async -> DepartureOutcome {
        guard consent.subject == .account(account) else {
            Log.identity.error("departure refused: the consent names another subject")
            return .refused(.consentForAnotherSubject)
        }
        if case .ended(let end) = await session.session(of: account) {
            Log.identity.notice("departure refused: the session already ended")
            return .refused(.sessionAlreadyEnded(end))
        }
        switch await race(operation, responder: responder) {
        case .operation(.ended(.succeeded)):
            Log.identity.notice("\(Operation.kindID, privacy: .public) succeeded")
            return await enterJournal(consent: consent)
        case .operation(let end):
            guard case .ended(let sessionEnd) = await session.session(of: account), sessionEnd.isDeparture else {
                Log.identity.notice("\(Operation.kindID, privacy: .public) did not succeed; the account stays")
                return .stayed(end)
            }
            Log.identity.notice("\(Operation.kindID, privacy: .public) ended unrecorded after the server ended the session")
            return await enterJournal(consent: consent)
        case .sessionEnded(let end) where end.isDeparture:
            Log.identity.notice("the server ended the session while \(Operation.kindID, privacy: .public) ran")
            return await enterJournal(consent: consent)
        case .sessionEnded:
            Log.identity.notice("the session ended otherwise while \(Operation.kindID, privacy: .public) ran; the account stays")
            return .stayed(.notOwned)
        }
    }

    /// The operation's end or the session's, whichever comes first; the other is cancelled and awaited.
    private func race<Operation: SessionEndingOperation>(_ operation: Operation, responder: any UIAResponder) async -> DepartureRace {
        let runner = runner
        let session = session
        let account = account
        return await withTaskGroup(of: DepartureRace?.self) { group in
            group.addTask { .operation(await runner.run(operation, responder: responder)) }
            group.addTask { await session.sessionEnd(of: account).map(DepartureRace.sessionEnded) }
            while let next = await group.next() {
                if let next {
                    group.cancelAll()
                    return next
                }
            }
            // Unreachable: the operation's child always answers; a cancelled departure reads as cancelled.
            return .operation(.ended(.cancelled))
        }
    }

    /// Enters the journal with `consent`.
    private func enterJournal(consent: DestructiveConsent) async -> DepartureOutcome {
        do throws(LogoutStartFailure) {
            let stage = try await journal.enterJournal(account, consent: consent)
            Log.identity.notice("logout journal entered after the departure")
            return .journalEntered(stage)
        } catch {
            Log.identity.error("the session ended but the journal was not entered: \(String(describing: error), privacy: .public)")
            return .journalNotEntered(error)
        }
    }
}

/// What ended first while a departure ran.
private enum DepartureRace: Sendable {
    /// The runner answered.
    case operation(OwnerOperationEnd)
    /// The registry showed the session ended.
    case sessionEnded(DeviceSessionEnd)
}

/// How a departure ended.
package enum DepartureOutcome: Sendable, Equatable {
    /// The server ended the session (the operation succeeded, or the registry showed the device destroyed while it
    /// ran) and the account entered the logout journal; this is the stage it holds.
    case journalEntered(AccountStage)
    /// The operation did not succeed (failed, cancelled, parked for something else, not owned here, or the session
    /// ended for another reason while it ran): nothing local changed.
    case stayed(OwnerOperationEnd)
    /// Nothing was sent.
    case refused(DepartureRefusal)
    /// The server ended the session but the journal could not be entered; the session is gone either way, and the
    /// retired-session sheet offers the removal once the coordinator retires the store.
    case journalNotEntered(LogoutStartFailure)
}

/// Why a departure sent nothing.
package enum DepartureRefusal: Sendable, Equatable {
    /// The consent names something other than the departing account.
    case consentForAnotherSubject
    /// This device's session had already ended this way: there is nothing to deactivate or sign out from here.
    case sessionAlreadyEnded(DeviceSessionEnd)
}

/// How a user-started intent ended.
package enum OperationIntentEnd: Sendable, Equatable {
    /// It did what it was for.
    case succeeded
    /// The user cancelled it (at the authentication sheet or before).
    case cancelled
    /// It failed for good.
    case failed(TerminalReason)
    /// It waits for something else than the user's authentication (a signed-out session, a restriction, repair).
    case parked(ParkReason)
}

/// How running an operation in the owner ended.
package enum OwnerOperationEnd: Sendable, Equatable {
    /// The intent ended this way.
    case ended(OperationIntentEnd)
    /// This process does not own the account now.
    case notOwned
    /// The account's store could not be read or written.
    case storeUnreadable(StoreFailure)
}
