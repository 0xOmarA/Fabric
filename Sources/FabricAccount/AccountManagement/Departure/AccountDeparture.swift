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
/// anything is sent, so a consent for another subject never deactivates an account it cannot wipe. The operation
/// runs as its intent in the account's owner (UIA through the sheet); only when it succeeded does the account enter
/// the journal, whose steps then run in either process. An operation that failed, was cancelled or parks for
/// something else leaves the account as it is, and the settings show why. After the success the token is dead, so
/// the coordinator may already have retired the store (`deviceRevoked`) when the journal is entered: the journal
/// accepts a retired account, and its server logout finds the token ended.
///
/// ```swift
/// let departure = AccountDeparture(account: account, runner: operations, journal: process.journal)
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

    /// The departure of `account`, running its operation through `runner` and entering `journal`.
    package init(account: AccountKey, runner: any AccountOperationRunner, journal: any LogoutJournalEntry) {
        self.account = account
        self.runner = runner
        self.journal = journal
    }

    /// Runs `operation` with the user's `consent`, answering its authentication through `responder`, and enters
    /// the logout journal once it succeeded.
    package func depart<Operation: SessionEndingOperation>(
        _ operation: Operation, consent: DestructiveConsent, responder: any UIAResponder
    ) async -> DepartureOutcome {
        guard consent.subject == .account(account) else {
            Log.identity.error("departure refused: the consent names another subject")
            return .refused(.consentForAnotherSubject)
        }
        let end = await runner.run(operation, responder: responder)
        guard case .ended(.succeeded) = end else {
            Log.identity.notice("\(Operation.kindID, privacy: .public) did not succeed; the account stays")
            return .stayed(end)
        }
        do throws(LogoutStartFailure) {
            let stage = try await journal.enterJournal(account, consent: consent)
            Log.identity.notice("\(Operation.kindID, privacy: .public) succeeded; logout journal entered")
            return .journalEntered(stage)
        } catch {
            Log.identity.error(
                "\(Operation.kindID, privacy: .public) succeeded but the journal was not entered: \(String(describing: error), privacy: .public)")
            return .journalNotEntered(error)
        }
    }
}

/// How a departure ended.
package enum DepartureOutcome: Sendable, Equatable {
    /// The server ended the session and the account entered the logout journal; this is the stage it holds.
    case journalEntered(AccountStage)
    /// The operation did not succeed (failed, cancelled, parked for something else, not owned here): nothing
    /// local changed.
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
