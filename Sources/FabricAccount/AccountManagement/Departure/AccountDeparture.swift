package import FabricCore
package import FabricStore
package import FabricWork
internal import Synchronization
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

/// A runner that can record an operation before following it, so a confirmed act is kept even when the work following it
/// is cancelled (the quit cancels the window's work in flight): `record` writes the intent and nothing else, `follow`
/// follows a recorded intent to its end as `run` does. `OwnerOperations` is the production one.
package protocol RecordingOperationRunner: AccountOperationRunner {
    /// Writes `operation`'s intent under `ticket`, asking the server nothing.
    func record<Operation: AccountOperation>(_ operation: Operation, ticket: OperationTicket) async -> OperationIntentRecord
    /// Follows the intent `ticket` names, of `Operation`, to its end, answering its authentication through `responder`.
    func follow<Operation: AccountOperation>(_ kind: Operation.Type, ticket: OperationTicket, responder: any UIAResponder) async -> OwnerOperationEnd
}

/// Whether an operation's intent was written.
package enum OperationIntentRecord: Sendable, Equatable {
    /// It is in the owner, to be followed.
    case recorded
    /// It was not written, and the operation ended this way.
    case notRecorded(OwnerOperationEnd)
}

/// A runner whose runs a departure can follow and withdraw (EI 1.34 "Account departure", CR-W14-25): the intent is
/// written under the ID and trace of a ticket the departure chose, so the departure can report how far its request got
/// and cancel the intent in the owner whether or not the run is still going. `OwnerOperations` is the production one.
package protocol DepartureRunner: AccountOperationRunner {
    /// Runs `operation` as the intent `ticket` names, telling `progress` every change of where it stands, to its end,
    /// with the receipt its answer left when it succeeded.
    func run<Operation: AccountOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void
    ) async -> TicketedRun

    /// Cancels the intent `ticket` names in the account's owner (IntentControl's cancel): removed while nothing it sent
    /// can have taken effect (unwritten bytes, a parked authentication step), otherwise left as it is.
    func withdraw(_ ticket: OperationTicket) async -> OperationWithdrawal
}

/// The identity a run's intent is written under: its ID, and the trace its requests carry (which keys its receipt).
package struct OperationTicket: Sendable, Equatable {
    /// The intent's ID.
    package let id: IntentID
    /// The intent's trace.
    package let trace: TraceID

    /// A ticket of its parts.
    package init(id: IntentID, trace: TraceID) {
        self.id = id
        self.trace = trace
    }

    /// A new ticket.
    package static func random() -> OperationTicket {
        OperationTicket(id: IntentID.random(), trace: TraceID.random())
    }
}

/// How a ticketed run ended.
package struct TicketedRun: Sendable, Equatable {
    /// The run's end.
    package let end: OwnerOperationEnd
    /// What the answer of a succeeded run left (`OperationReceipts`); none otherwise, or when it was not kept here.
    package let receipt: OperationReceipt?

    /// A run's end and receipt.
    package init(end: OwnerOperationEnd, receipt: OperationReceipt?) {
        self.end = end
        self.receipt = receipt
    }
}

/// Where a run's intent stands, read from its row after every commit that touches it (DESIGN 3.30.5's four states).
package enum OperationProgress: Sendable, Equatable {
    /// The intent is not written yet.
    case notWritten
    /// It is parked `interactiveAuthRequired` with the server's challenge, waiting for the user's answer.
    case awaitingUser
    /// A live row of its serial lane is ahead of it (`IntentRecords.lanePlace`): the engine never started it.
    case queued
    /// It heads its lane with no challenge stored: the engine may send its request at any moment.
    case inFlight
}

/// What a withdrawal of a run's intent did.
package enum OperationWithdrawal: Sendable, Equatable {
    /// The intent was removed: nothing it sent took effect, and nothing goes out later.
    case removed
    /// The intent's request may already have left (frozen bytes) or the intent already ended: it was left as it is.
    case tooLate
    /// No row: the intent was never written, or it ended and its row went.
    case noIntent
    /// This process does not own the account now; nothing changed.
    case notOwned
    /// The owner's transaction failed; nothing changed.
    case failed(StoreFailure)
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
/// owner that yields between the response and the recording transaction leaves the intent pending, and its resend in
/// the next owner finds the token dead and parks `signedOut`. (A retirement on the dead token first lets the requests
/// already on the wire record their answers, within `AccountRuntime.wireSettleBound`.) So while the operation runs, the departure also watches the registry, and when the session ended it
/// asks how far the operation got (the runner, cancelled, answers from the intent's row read after the session
/// ended). A run whose request is out when the server destroys the device or the journal is entered is first given
/// `answerGrace` to answer by itself: its success is what ended the session, and the owner records it in the
/// transaction after the response, which can come after another request had the end recorded. The server destroying this device (`retired(.deviceRevoked)`) or the account entering the journal counts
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
/// The run's progress is published from the intent's row (`OperationProgress`, CR-W14-25): not written, waiting for the
/// user's answer to a challenge, queued behind another operation of `.serial(.accountSecurity)`, or in flight. The
/// user's Cancel is `cancel()`: it cancels the written intent in the owner first (`DepartureRunner.withdraw`), and only
/// then the run, so an intent cancelled while queued or parked never sends later, and a row the cancel removed reads as
/// cancelled, never as the success a vanished row would otherwise mean. `cancel()` also removes the intent of a run that
/// already ended while it was queued or parked (the outcome sheet's Cancel Request).
///
/// ```swift
/// let departure = AccountDeparture(account: account, runner: operations, journal: process.journal, session: watch, time: time)
/// switch await departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: sheet) {
/// case .journalEntered: close()
/// case .journalEnteredUnconfirmed: showUnconfirmed()
/// case .sessionEndedElsewhere(let end): showRetired(end)
/// case .stayed(let end): show(end)
/// case .refused, .journalNotEntered: showFault()
/// }
/// ```
package final class AccountDeparture: Sendable {
    /// The account that departs.
    private let account: AccountKey
    /// Runs the operation in the account's owner.
    private let runner: any DepartureRunner
    /// The logout journal.
    private let journal: any LogoutJournalEntry
    /// Whether this device's session still exists.
    private let session: any SessionWatch
    /// The process's clocks, on which a run whose request is out is given `answerGrace` to answer after the session
    /// ended.
    private let time: TimeSource
    /// The current or last run and the user's cancel of it.
    private let state = Mutex(DepartureState.idle)

    /// How long a run whose request is out may still answer once the session ended as its own success ends it: the
    /// owner records the success in the transaction after the response, which a loaded Mac can delay by seconds, while
    /// another request carrying the dead token already had the session's end recorded in the registry.
    package static let answerGrace = Duration.seconds(15)

    /// The departure of `account`, running its operation through `runner`, watching its session through `session`,
    /// entering `journal` and timing on `time`.
    package init(account: AccountKey, runner: any DepartureRunner, journal: any LogoutJournalEntry, session: any SessionWatch, time: TimeSource) {
        self.account = account
        self.runner = runner
        self.journal = journal
        self.session = session
        self.time = time
    }

    /// Where the current run stands, or the last one stood (`notWritten` before any run).
    package var progress: OperationProgress {
        state.withLock { $0.progress }
    }

    /// Runs `operation` with the user's `consent`, answering its authentication through `responder` and telling
    /// `progress` every change of where its intent stands, and enters the logout journal once it succeeded, or once the
    /// server ended this device's session after a request that can take effect may have left. One departure runs at a
    /// time; a second while one runs is refused.
    package func depart<Operation: SessionEndingOperation>(
        _ operation: Operation, consent: DestructiveConsent, responder: any UIAResponder,
        progress: @escaping @Sendable (OperationProgress) -> Void = { _ in }
    ) async -> DepartureOutcome {
        guard consent.subject == .account(account) else {
            Log.identity.error("departure refused: the consent names another subject")
            return .refused(.consentForAnotherSubject)
        }
        let ticket = OperationTicket.random()
        let cancelling = TrackedStream<OperationWithdrawal>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let cancels = cancelling.stream
        let cancel = cancelling.continuation
        let started = state.withLock { state -> Bool in
            guard !state.isRunning else {
                return false
            }
            state = DepartureState(ticket: ticket, run: .running(cancel), cancel: .none, progress: .notWritten)
            return true
        }
        guard started else {
            Log.identity.notice("departure refused: another departure of the account is running")
            return .refused(.anotherDepartureRunning)
        }
        progress(.notWritten)
        if case .ended(let end) = await session.session(of: account) {
            state.withLock { $0.run = .ended }
            Log.identity.notice("departure refused: the session already ended")
            return .refused(.sessionAlreadyEnded(end))
        }
        let report: @Sendable (OperationProgress) -> Void = { [self] now in
            state.withLock { $0.progress = now }
            progress(now)
        }
        let run = await cancellable(operation, ticket: ticket, responder: responder, progress: report, cancels: cancels)
        let cancelled = await afterCancel(run.end, ticket: ticket)
        state.withLock { $0.run = .ended }
        if let cancelled {
            Log.identity.notice("\(Operation.kindID, privacy: .public) cancelled by the user")
            return .stayed(cancelled)
        }
        switch (Self.reach(of: run.end), run.session) {
        case (.recorded, _):
            Log.identity.notice("\(Operation.kindID, privacy: .public) succeeded")
            return await enterJournal(consent: consent, confirmation: .recorded(run.receipt))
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

    /// The user's Cancel (CR-W14-25): cancels the intent of the current run, or of the last one when it ended queued or
    /// parked, in the owner first, and then the run, which answers `stayed(.ended(.cancelled))` once the intent was
    /// removed. An intent whose request may already have left is left as it is (`tooLate`): the run then answers as it
    /// ends. Nothing to cancel before any run.
    package func cancel() async -> DepartureCancellation {
        let answering = TrackedStream<OperationWithdrawal>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let answers = answering.stream
        let answer = answering.continuation
        let ticket = state.withLock { state -> OperationTicket? in
            guard let ticket = state.ticket else {
                return nil
            }
            if case .none = state.cancel {
                state.cancel = .requested(answers)
            }
            return ticket
        }
        guard let ticket else {
            return .nothingToCancel
        }
        let withdrawal = await runner.withdraw(ticket)
        let signal = state.withLock { state -> TrackedStream<OperationWithdrawal>.Continuation? in
            if case .requested = state.cancel {
                state.cancel = .withdrawn(withdrawal)
            }
            guard case .running(let signal) = state.run else {
                return nil
            }
            return signal
        }
        _ = answer.yield(withdrawal)
        answer.finish()
        _ = signal?.yield(withdrawal)
        Log.identity.notice("departure cancel: \(cases: withdrawal)")
        return DepartureCancellation(withdrawal)
    }

    /// The run, ended early by the user's cancel: `cancels` carries the withdrawal `cancel()` made, after which the run is
    /// cancelled and its own answer (read after the cancellation) awaited.
    private func cancellable<Operation: SessionEndingOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void,
        cancels: TrackedStream<OperationWithdrawal>
    ) async -> DepartureRun {
        await withTrackedTaskGroup(in: .current, of: DepartureStep.self) { group in
            group.addTask("departure.run") { .ran(await self.race(operation, ticket: ticket, responder: responder, progress: progress)) }
            group.addTask("departure.cancel") {
                for await _ in cancels {
                    return .cancelRequested
                }
                return .cancelRequested
            }
            var finished: DepartureRun?
            while let next = await group.next() {
                switch next {
                case .ran(let run):
                    finished = run
                    group.cancelAll()
                case .cancelRequested where finished == nil:
                    group.cancelAll()
                case .cancelRequested:
                    continue
                }
            }
            // Unreachable without an answer: the run's child always answers; one that never did may have sent anything.
            if let finished {
                return finished
            }
            return DepartureRun(end: .interrupted(.mayHaveLeft), session: await session.session(of: account), receipt: nil)
        }
    }

    /// The end a run had once the user cancelled it, or none when the user did not cancel or the cancel came too late
    /// to change it. A row the cancel removed reads as cancelled; a run that ended queued or parked because the cancel
    /// cancelled it before its intent was written (or between the first withdrawal and the write) is withdrawn again
    /// now that nothing writes it any more.
    private func afterCancel(_ end: OwnerOperationEnd, ticket: OperationTicket) async -> OwnerOperationEnd? {
        guard let withdrawal = await withdrawal() else {
            return nil
        }
        switch (end, withdrawal) {
        case (.ended(.succeeded), .removed), (.ended(.cancelled), _), (.interrupted(.held(.notWritten)), _):
            return .ended(.cancelled)
        case (.interrupted(.held(.queued)), _), (.interrupted(.held(.awaitingUser)), _):
            switch await runner.withdraw(ticket) {
            case .removed, .noIntent: return .ended(.cancelled)
            case .tooLate: return .interrupted(.mayHaveLeft)
            case .notOwned, .failed: return end
            }
        default:
            return nil
        }
    }

    /// The withdrawal the user's cancel made, awaiting a cancel that is still withdrawing (`cancel()` always answers
    /// once its withdrawal was written); none without a cancel.
    private func withdrawal() async -> OperationWithdrawal? {
        let pending = state.withLock { state -> DepartureCancel in state.cancel }
        switch pending {
        case .none:
            return nil
        case .withdrawn(let withdrawal):
            return withdrawal
        case .requested(let answers):
            for await withdrawal in answers {
                return withdrawal
            }
            return state.withLock { state -> OperationWithdrawal? in
                guard case .withdrawn(let withdrawal) = state.cancel else {
                    return nil
                }
                return withdrawal
            }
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
        case .ended(.cancelled), .ended(.failed(.rejected, _)), .ended(.failed(.cancelled, _)), .ended(.failed(.notPermittedByServer, _)),
            .ended(.parked(.interactiveAuthRequired)), .ended(.authenticationUnavailable), .interrupted(.held), .notOwned:
            .none
        case .ended(.failed), .ended(.parked), .interrupted(.mayHaveLeft), .storeUnreadable:
            .possible
        }
    }

    /// The operation's end and the session's standing then. When the session ends first the runner is cancelled and
    /// its answer awaited: it reads the intent after the session ended, so a request it reports as not sent was not
    /// sent before the end either. A run whose request is out when the session ends as its success would end it is
    /// first given `answerGrace` to answer by itself, so a success recorded just after the end is confirmed. When the
    /// runner ends first the session is read again.
    private func race<Operation: SessionEndingOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void
    ) async -> DepartureRun {
        let runner = runner
        let session = session
        let account = account
        let time = time
        return await withTrackedTaskGroup(in: .current, of: DepartureRace.self) { group in
            group.addTask("departure.operation") {
                .operation(await runner.run(operation, ticket: ticket, responder: responder, progress: progress))
            }
            group.addTask("departure.sessionEnd") { .sessionEnded(await session.sessionEnd(of: account)) }
            var ended: DeviceSessionEnd?
            while let next = await group.next() {
                switch next {
                case .operation(let run):
                    group.cancelAll()
                    guard let ended else {
                        return DepartureRun(end: run.end, session: await session.session(of: account), receipt: run.receipt)
                    }
                    return DepartureRun(end: run.end, session: .ended(ended), receipt: run.receipt)
                case .sessionEnded(let end?):
                    ended = end
                    // An end the operation's own success makes, while its request is out: the success kills the token, so
                    // another request may have had the end recorded before the owner records the success. The run's
                    // own answer confirms it however the two arrive, so it is awaited for `answerGrace`; a success that
                    // is never recorded (EI 1.34) is then cancelled and answers how far its request got.
                    guard end.isDeparture, self.progress == .inFlight else {
                        group.cancelAll()
                        continue
                    }
                    group.addTask("departure.answerGrace") {
                        try? await time.continuous.sleep(for: Self.answerGrace)
                        return .graceEnded
                    }
                case .graceEnded:
                    group.cancelAll()
                case .sessionEnded(.none):
                    continue
                }
            }
            // Unreachable: the operation's child always answers; a run that never answered may have sent anything.
            return DepartureRun(end: .interrupted(.mayHaveLeft), session: await session.session(of: account), receipt: nil)
        }
    }

    /// Enters the journal with `consent` after an operation whose success is `confirmation`.
    private func enterJournal(consent: DestructiveConsent, confirmation: DepartureConfirmation) async -> DepartureOutcome {
        do throws(LogoutStartFailure) {
            let stage = try await journal.enterJournal(account, consent: consent)
            Log.identity.notice("logout journal entered after the departure")
            switch confirmation {
            case .recorded(let receipt): return .journalEntered(stage, DepartureReceipt(receipt))
            case .unrecorded: return .journalEnteredUnconfirmed(stage)
            }
        } catch {
            Log.identity.error("the session ended but the journal was not entered: \(cases: error)")
            return .journalNotEntered(error)
        }
    }
}

/// What ended first while a departure ran.
private enum DepartureRace: Sendable {
    /// The runner answered.
    case operation(TicketedRun)
    /// The registry showed the session ended; none when the watch was cancelled first.
    case sessionEnded(DeviceSessionEnd?)
    /// The run whose request was out when the session ended had `answerGrace` to answer (or the wait was cancelled).
    case graceEnded
}

/// How a departure's operation ended, and where the session stood then.
private struct DepartureRun: Sendable {
    /// The runner's answer.
    let end: OwnerOperationEnd
    /// The session, as the watch showed it when it ended first, or as read after the runner answered.
    let session: DeviceSessionStanding
    /// What the answer of a succeeded operation left.
    let receipt: OperationReceipt?
}

/// What ended first while a departure's run could be cancelled.
private enum DepartureStep: Sendable {
    /// The run answered.
    case ran(DepartureRun)
    /// The user's cancel withdrew the intent; the run is cancelled next.
    case cancelRequested
}

/// A departure's current or last run.
private struct DepartureState: Sendable {
    /// The ticket of the current or last run; none before any run.
    var ticket: OperationTicket?
    /// Whether that run is going.
    var run: DepartureRunState
    /// The user's cancel of it.
    var cancel: DepartureCancel
    /// Where its intent stands.
    var progress: OperationProgress

    /// No run yet.
    static let idle = DepartureState(ticket: nil, run: .ended, cancel: .none, progress: .notWritten)

    /// Whether a run is going.
    var isRunning: Bool {
        if case .running = run { true } else { false }
    }
}

/// Whether a departure's run is going.
private enum DepartureRunState: Sendable {
    /// It is, and this ends it early with the user's withdrawal.
    case running(TrackedStream<OperationWithdrawal>.Continuation)
    /// It ended (or none started).
    case ended
}

/// The user's cancel of a departure's run.
private enum DepartureCancel: Sendable {
    /// None.
    case none
    /// Asked: the withdrawal is being written, and this answers it once.
    case requested(TrackedStream<OperationWithdrawal>)
    /// Written, with this answer.
    case withdrawn(OperationWithdrawal)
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
    /// The intent's success was recorded, with what its answer left.
    case recorded(OperationReceipt?)
    /// The session ended after a request may have taken effect, its answer unrecorded.
    case unrecorded
}

/// What the user's Cancel of a departure did (`AccountDeparture.cancel()`).
package enum DepartureCancellation: Sendable, Equatable {
    /// The intent was removed: nothing was sent that took effect, and nothing goes out later, also after a relaunch.
    case removed
    /// The request may already have left, or the intent already ended: the run answers how it ended.
    case tooLate
    /// No departure ran, or its intent was never written.
    case nothingToCancel
    /// The intent could not be removed now (another process owns the account, or the store failed): it stays.
    case notRemoved

    /// What the withdrawal of the run's intent means for the user.
    init(_ withdrawal: OperationWithdrawal) {
        switch withdrawal {
        case .removed: self = .removed
        case .tooLate: self = .tooLate
        case .noIntent: self = .nothingToCancel
        case .notOwned, .failed: self = .notRemoved
        }
    }
}

/// What a departure's recorded success said beyond itself.
package enum DepartureReceipt: Sendable, Equatable {
    /// The homeserver's `id_server_unbind_result` of a deactivation.
    case identityServerUnbind(IdentityServerUnbindResult)
    /// Nothing reported: sign out everywhere, or a deactivation whose answer was not kept in this process.
    case notReported

    /// The receipt of an operation's answer.
    init(_ receipt: OperationReceipt?) {
        switch receipt {
        case .identityServerUnbind(let result): self = .identityServerUnbind(result)
        case .none: self = .notReported
        }
    }
}

/// How a departure ended.
package enum DepartureOutcome: Sendable, Equatable {
    /// The operation's success was recorded (the account is deactivated, or every session signed out) and the account
    /// entered the logout journal; this is the stage it holds, with what the server's answer said of the identity
    /// server's unbind.
    case journalEntered(AccountStage, DepartureReceipt)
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
    /// Another departure of the account is running: the user answers that one first.
    case anotherDepartureRunning
}

/// How a user-started intent ended.
package enum OperationIntentEnd: Sendable, Equatable {
    /// It did what it was for.
    case succeeded
    /// The user cancelled it (at the authentication sheet or before).
    case cancelled
    /// It failed for good; `said` is what the server said when it refused it, if it said anything (C-426).
    case failed(TerminalReason, said: UserText? = nil)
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
