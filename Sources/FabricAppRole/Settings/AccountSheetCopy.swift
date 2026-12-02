internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricUI
internal import os

/// What Account Information's departure consents and a guest's Create an Account sheet show after their run (DESIGN
/// 3.30.5's outcome table, 3.22.11's upgrade outcomes): each end of the engine's typed results chosen by an exhaustive
/// switch, so a new end asks for its sentence.
enum AccountSheetCopy {
    /// The consent's state after `outcome` of `action` for `user` on `server`: nil where the table closes the sheet (a
    /// sign-out everywhere that entered the journal, a cancelled run, a run that wrote nothing).
    static func sheet(after outcome: DepartureOutcome, of action: AccountDepartureAction, user: String, server: String) -> DepartureSheetState? {
        let signOutAll = action == .signOutOfAllDevices
        let sentences: [String]
        var cancelRequest = false
        var title = "Request Couldn’t Be Completed"
        switch outcome {
        case .journalEntered(_, let receipt):
            guard !signOutAll else {
                return nil
            }
            title = "Account Deactivated"
            sentences = [L10n.departureDeactivated()] + (receipt == .identityServerUnbind(.noSupport) ? [L10n.departureUnbindMayRemain()] : [])
        case .journalEnteredUnconfirmed:
            title = "Request Outcome Unconfirmed"
            sentences = [
                L10n.departureUnconfirmed(server: server), signOutAll ? L10n.departureUnconfirmedSessions() : L10n.departureUnconfirmedDeactivation(),
            ]
        case .sessionEndedElsewhere:
            title = "Session Ended Elsewhere"
            sentences = [signOutAll ? L10n.departureSessionEndedSignOutAll(user: user) : L10n.departureSessionEndedDeactivate(user: user)]
        case .refused(.sessionAlreadyEnded):
            sentences = [L10n.departureAlreadySignedOut(user: user)]
        case .refused(.consentForAnotherSubject):
            Log.ui.fault("a departure's consent named another account")
            sentences = [L10n.departureConsentMismatch()]
        case .refused(.anotherDepartureRunning):
            sentences = [L10n.departureAnotherRunning()]
        case .journalNotEntered:
            sentences = [
                signOutAll ? L10n.departureJournalNotEnteredSignOutAll(server: server) : L10n.departureJournalNotEnteredDeactivate(server: server, user: user)
            ]
        case .stayed(let end):
            switch end {
            case .ended(.succeeded), .ended(.cancelled), .interrupted(.held(.notWritten)):
                return nil
            case .ended(.failed), .ended(.authenticationUnavailable):
                sentences = [L10n.departureFailed(server: server)]
            case .ended(.parked):
                sentences = [L10n.departureParked()]
            case .interrupted(.held(.queued)):
                sentences = [signOutAll ? L10n.departureQueuedSignOutAll() : L10n.departureQueuedDeactivate(user: user)]
                cancelRequest = true
            case .interrupted(.held(.awaitingUser)):
                title = "Authentication Required"
                sentences = [L10n.departureAwaitingUserDeactivate(user: user)]
            case .interrupted(.mayHaveLeft):
                title = "Request Outcome Unconfirmed"
                sentences = [mayHaveLeft(action, user: user, server: server)]
            case .notOwned:
                sentences = [L10n.departureNotOwned(user: user)]
            case .storeUnreadable:
                sentences = [L10n.departureStoreUnreadable()]
            }
        }
        return .outcome(action, sentences, cancelRequest: cancelRequest, title: title)
    }

    /// The consent's state after a run that never reached the departure (the server's facts changed under the button).
    static func sheet(after result: AccountDepartureResult, of action: AccountDepartureAction, user: String, server: String) -> DepartureSheetState? {
        switch result {
        case .departed(let outcome): sheet(after: outcome, of: action, user: user, server: server)
        case .openedAccountPage: nil
        case .notOffered, .serverFactsUnknown, .needsFullAccount: .outcome(action, [L10n.departureFailed(server: server)], cancelRequest: false)
        }
    }

    /// The outcome after Cancel Request (or the awaiting-user removal) answered `cancellation`: closed once the intent
    /// is gone, the may-have-left sentence when it headed its lane meanwhile, and the request-stays sentence with
    /// Cancel Request again when it could not be removed.
    static func sheet(afterCancelling cancellation: DepartureCancellation, of action: AccountDepartureAction, user: String, server: String, shown: [String])
        -> DepartureSheetState?
    {
        switch cancellation {
        case .removed, .nothingToCancel: nil
        case .tooLate: .outcome(action, [mayHaveLeft(action, user: user, server: server)], cancelRequest: false, title: "Request Outcome Unconfirmed")
        case .notRemoved: .outcome(action, shown + [L10n.departureRequestStays()], cancelRequest: true)
        }
    }

    /// The sentence of a request that may already have left.
    private static func mayHaveLeft(_ action: AccountDepartureAction, user: String, server: String) -> String {
        switch action {
        case .signOutOfAllDevices: L10n.departureMayHaveLeftSignOutAll(server: server)
        case .deactivate: L10n.departureMayHaveLeftDeactivate(server: server, user: user)
        }
    }

    /// Create an Account's state after `outcome` for the guest on `server`: Ready, the server's refusal with Create New
    /// Account…, the other ends' sentences, or the fields again with why (none after the user cancelled a stage).
    static func sheet(after outcome: GuestUpgradeOutcome, server: String) -> GuestUpgradeSheetState {
        switch outcome {
        case .upgraded, .upgradedOnNewDevice:
            .ready
        case .notOffered, .notUpgraded:
            .notOffered(L10n.guestUpgradeNotOffered(server: server))
        case .separateAccount(let session):
            .ended(L10n.guestUpgradeSeparate(user: session.userId.rawValue))
        case .continuityFailed:
            .ended(L10n.guestUpgradeContinuityFailed())
        case .failed(let failure):
            .editing(problem: SignInNotice(failure).map { L10n.guestUpgradeFailed() + " " + AuthCopy.notice($0) })
        }
    }
}
