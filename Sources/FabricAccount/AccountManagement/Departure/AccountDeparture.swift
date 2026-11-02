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
/// `signedOut`. So while the operation runs, the departure also watches the registry, and when the session ended it
/// asks how far the operation got (the runner, cancelled, answers from the intent's row read after the session
/// ended). The server destroying this device (`retired(.deviceRevoked)`) or the account entering the journal counts
/// as the departure only when a request that can take effect may have left: the intent heads its lane with a request
/// the engine may have sent, or it ended in a way that follows a send (a park for something other than the user, a
/// failure other than the server's refusal, an unreadable store). Such a departure is `journalEnteredUnconfirmed`:
/// this Mac's session is gone, which is what the consent was for, but nothing recorded that the account was
/// deactivated or the other sessions signed out, and the settings say so. An intent parked for the user's answer to
/// a challenge (that challenge answered its latest request, so nothing took effect, and nothing goes out until the
/// user answers), one queued behind another intent of `.serial(.accountSecurity)`, one never written, one the user
/// cancelled and one the server refused sent nothing that took effect: the device was removed some other way
/// (another device, an administrator), the departure enters nothing and answers `sessionEndedElsewhere`, and the
/// retired-session sheet takes over. Any other end of the session (a retirement for another reason, a removal) is
/// `sessionEndedElsewhere` too; an operation that failed, was cancelled or parks for something else while the session
/// still exists changes nothing local, and the settings show why. The journal accepts a retired account, and its
/// server logout finds the token ended.
///
/// ```swift
/// let departure = AccountDeparture(account: account, runner: operations, journal: process.journal, session: watch)
/// switch await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet) {
/// case .journalEntered: close()
/// case .journalEnteredUnconfirmed: showUnconfirmed()
/// case .sessionEndedElsewhere(let end): showRetired(end)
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
    /// the logout journal once it succeeded, or once the server ended this device's session after a request that can
    /// take effect may have left.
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
        let run = await race(operation, responder: responder)
        switch (Self.reach(of: run.end), run.session) {
        case (.recorded, _):
            Log.identity.notice("\(Operation.kindID, privacy: .public) succeeded")
            return await enterJournal(consent: consent, confirmation: .recorded)
        case (.possible, .ended(let end)) where end.isDeparture:
            Log.identity.notice("the server ended the session after \(Operation.kindID, privacy: .public) may have been sent")
            return await enterJournal(consent: consent, confirmation: .unrecorded)
        case (.possible, .ended(let end)):
            Log.identity.notice("the session ended otherwise while \(Operation.kindID, privacy: .public) ran; the account stays")
            return .sessionEndedElsewhere(end)
        case (.none, .ended(let end)):
            Log.identity.notice("the session ended before \(Operation.kindID, privacy: .public) could take effect; the account stays")
            return .sessionEndedElsewhere(end)
        case (.possible, .exists), (.none, .exists):
            Log.identity.notice("\(Operation.kindID, privacy: .public) did not succeed; the account stays")
            return .stayed(run.end)
        }
    }

    /// Whether the request of a run that ended with `end` may have taken effect on the server. A request sent after
    /// one that took effect carries a dead token, which ends the session (a `signedOut` park), never the server's
    /// refusal; a challenge answers a request that did nothing, also when no answer to it could be finished; and a
    /// request the server's facts withheld (`notPermittedByServer`) was never sent.
    private static func reach(of end: OwnerOperationEnd) -> RequestReach {
        switch end {
        case .ended(.succeeded):
            .recorded
        case .ended(.cancelled), .ended(.failed(.rejected)), .ended(.failed(.cancelled)), .ended(.failed(.notPermittedByServer)),
            .ended(.parked(.interactiveAuthRequired)), .ended(.authenticationUnavailable), .interrupted(.held), .notOwned:
            .none
        case .ended(.failed), .ended(.parked), .interrupted(.mayHaveLeft), .storeUnreadable:
            .possible
        }
    }

    /// The operation's end and the session's standing then. When the session ends first the runner is cancelled and
    /// its answer awaited: it reads the intent after the session ended, so a request it reports as not sent was not
    /// sent before the end either. When the runner ends first the session is read again.
    private func race<Operation: SessionEndingOperation>(_ operation: Operation, responder: any UIAResponder) async -> DepartureRun {
        let runner = runner
        let session = session
        let account = account
        return await withTrackedTaskGroup(in: .current, of: DepartureRace.self) { group in
            group.addTask("departure.operation") { .operation(await runner.run(operation, responder: responder)) }
            group.addTask("departure.sessionEnd") { .sessionEnded(await session.sessionEnd(of: account)) }
            var ended: DeviceSessionEnd?
            while let next = await group.next() {
                switch next {
                case .operation(let end):
                    group.cancelAll()
                    guard let ended else {
                        return DepartureRun(end: end, session: await session.session(of: account))
                    }
                    return DepartureRun(end: end, session: .ended(ended))
                case .sessionEnded(let end?):
                    ended = end
                    group.cancelAll()
                case .sessionEnded(.none):
                    continue
                }
            }
            // Unreachable: the operation's child always answers; a run that never answered may have sent anything.
            return DepartureRun(end: .interrupted(.mayHaveLeft), session: await session.session(of: account))
        }
    }

    /// Enters the journal with `consent` after an operation whose success is `confirmation`.
    private func enterJournal(consent: DestructiveConsent, confirmation: DepartureConfirmation) async -> DepartureOutcome {
        do throws(LogoutStartFailure) {
            let stage = try await journal.enterJournal(account, consent: consent)
            Log.identity.notice("logout journal entered after the departure")
            switch confirmation {
            case .recorded: return .journalEntered(stage)
            case .unrecorded: return .journalEnteredUnconfirmed(stage)
            }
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
    /// The registry showed the session ended; none when the watch was cancelled first.
    case sessionEnded(DeviceSessionEnd?)
}

/// How a departure's operation ended, and where the session stood then.
private struct DepartureRun: Sendable {
    /// The runner's answer.
    let end: OwnerOperationEnd
    /// The session, as the watch showed it when it ended first, or as read after the runner answered.
    let session: DeviceSessionStanding
}

/// Whether an operation's request may have taken effect on the server.
private enum RequestReach {
    /// The intent's success was recorded.
    case recorded
    /// A request that can take effect may have left; its answer was not recorded.
    case possible
    /// Nothing that can take effect left (never sent, held for the user or the lane, refused or cancelled).
    case none
}

/// Whether the journal follows a recorded success.
private enum DepartureConfirmation {
    /// The intent's success was recorded.
    case recorded
    /// The session ended after a request may have taken effect, its answer unrecorded.
    case unrecorded
}

/// How a departure ended.
package enum DepartureOutcome: Sendable, Equatable {
    /// The operation's success was recorded (the account is deactivated, or every session signed out) and the account
    /// entered the logout journal; this is the stage it holds.
    case journalEntered(AccountStage)
    /// The server ended this device's session after the operation's request may have left, and the account entered
    /// the logout journal; this is the stage it holds. No answer to the request was recorded, so whether the account
    /// was deactivated or the other sessions signed out is not known (the settings say so and point to the account's
    /// other sessions).
    case journalEnteredUnconfirmed(AccountStage)
    /// This device's session ended this way while nothing the operation sent could have taken effect (another device
    /// or an administrator removed it while the operation waited for the user or for its lane), or ended another way
    /// while it ran (a retirement for another reason, a removal): the journal was not entered, nothing on the server
    /// was deactivated or signed out by this operation, and the retired-session sheet takes over.
    case sessionEndedElsewhere(DeviceSessionEnd)
    /// The operation did not succeed while the session still exists (failed, cancelled, parked for something else,
    /// not owned here, or the departure itself was cancelled): nothing local changed.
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
    /// The server asks for authentication the sheet can never finish (`UIAImpasse`): the intent was cancelled without
    /// asking the user, so nothing it would change changed.
    case authenticationUnavailable(UIAImpasse)
}

/// How running an operation in the owner ended.
package enum OwnerOperationEnd: Sendable, Equatable {
    /// The intent ended this way.
    case ended(OperationIntentEnd)
    /// The run's task was cancelled before the intent ended; the intent stays in the owner as it is, and this is how
    /// far its request had got, read after the cancellation.
    case interrupted(OperationDelivery)
    /// This process does not own the account now.
    case notOwned
    /// The account's store could not be read or written.
    case storeUnreadable(StoreFailure)
}

/// How far an unfinished operation's request had got, as its intent's row shows it (EI 1.34 "Account departure").
package enum OperationDelivery: Sendable, Equatable {
    /// Nothing that can take effect has left, for this reason.
    case held(OperationHold)
    /// The intent heads its lane with a request the engine may already have sent; its answer is not recorded.
    case mayHaveLeft
}

/// Why nothing an unfinished operation sent can have taken effect.
package enum OperationHold: Sendable, Equatable {
    /// The run was cancelled before it wrote the intent.
    case notWritten
    /// The intent waits for the user's answer to the server's challenge: the challenge answered its latest request,
    /// which therefore did nothing, and nothing goes out until the user answers.
    case awaitingUser
    /// Another intent ahead of it holds its lane (`.serial(.accountSecurity)`), so the engine never started it.
    case queued
}
