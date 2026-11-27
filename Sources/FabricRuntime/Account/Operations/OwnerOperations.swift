
package import FabricAccount
package import FabricAPI
internal import FabricCore
package import FabricStore
package import FabricWork
internal import Synchronization
internal import os

/// Runs one user-started intent in the account's owner to its end (EI 1.34, ES 1.8.11): the intent is inserted by the
/// owner's writer, as the owner's command import inserts it, then followed through the account's change feed, and every
/// time it parks for user-interactive authentication the user's answer is asked through a `UIAResponder` (the sheet)
/// and applied to the parked intent in the owner, as the `account.provideInteractiveAuth` handler applies it.
///
/// It is FabricAccount's production `AccountOperationRunner`, so `AccountDeparture` runs deactivation and "Sign out
/// everywhere" through it before entering the logout journal.
///
/// The intent row exists from the insert's commit on, so a row that is gone afterwards means the intent succeeded (a
/// succeeded row is deleted in its recording transaction); no timer is involved, every answer comes with the commit that
/// made it. An account operation that failed for good, or that a lock or suspension parked (`accountRestricted`), is
/// removed once its end was read, so it never stays the head of `.serial(.accountSecurity)` in front of the user's next
/// operation (C54; CR-W12-72); `follow` alone, which identity operations use, keeps a failed or restricted intent, whose
/// retry or release resumes its journal (EI 1.28), since cancelling one halfway would skip its compensation.
///
/// A run whose task is cancelled before its intent ended stops changing the intent (an answer the sheet gives after the
/// cancellation is not applied) and answers `interrupted` with how far the request got, read from the row after the
/// cancellation: parked for the user's answer to a challenge, or queued behind another intent of its lane, nothing that
/// can take effect has left; heading its lane, the engine may have sent it (EI 1.34 "Account departure": the departure
/// cancels the run when the registry shows the session ended and counts the end only after a possible send).
///
/// ```swift
/// let end = await OwnerOperations(owner: surface.owner, readers: surface.readers, feed: surface.feed, context: uia, opener: browser)
///     .run(DeleteDevicesOperation(devices: [old]), responder: sheet)
/// ```
package struct OwnerOperations: DepartureRunner, RecordingOperationRunner {
    /// The account's owner.
    private let owner: OwnerAccess
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// Who the user is and where the fallback pages live, for the authentication sheet.
    private let context: UIAContext
    /// Opens a browser step's page when the user clicks Continue in Browser.
    private let opener: any BrowserPageOpener

    /// Operations of the account whose owner is `owner`, followed through `readers` and `feed`, asking with `context`
    /// and opening browser steps' pages through `opener`.
    package init(owner: OwnerAccess, readers: ReaderPool, feed: ChangeFeed, context: UIAContext, opener: any BrowserPageOpener) {
        self.owner = owner
        self.readers = readers
        self.feed = feed
        self.context = context
        self.opener = opener
    }

    /// Runs the account operation `operation` to its end, answering its authentication through `responder`.
    ///
    /// A run whose task is cancelled before the end (a form's deadline, its Stop, the form closing) gives its intent up
    /// when nothing it sent can have taken effect: one parked at its authentication step, which no sheet will answer
    /// any more, or one still queued behind another intent of its lane, which would otherwise reach the head with nobody
    /// to answer its challenge. Either would hold the account-security lane, and every later sign-out, password change,
    /// contact change and identity change behind it, for good (the fourth audit's A5). Such a run ends `cancelled`. A
    /// request that may have reached the server is left to finish (`interrupted(.mayHaveLeft)`). A departure follows its
    /// own ticket and withdraws it itself (`run(_:ticket:responder:progress:)`).
    package func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        let ticket = OperationTicket.random()
        let end = await run(operation, ticket: ticket, responder: responder, progress: { _ in }).end
        switch end {
        case .interrupted(.held(.awaitingUser)), .interrupted(.held(.queued)):
            switch await withdraw(ticket) {
            case .removed:
                Log.ui.notice("an account operation nobody waits for any more was withdrawn: \(cases: end)")
                return .ended(.cancelled)
            case let other:
                Log.ui.error("an account operation nobody waits for any more could not be withdrawn: \(cases: other)")
                return end
            }
        default:
            return end
        }
    }

    /// Runs `operation` as the intent `ticket` names (EI 1.34 "Account departure"), telling `progress` every change of
    /// where its row stands, to its end, with the receipt its answer left in the owner when it succeeded.
    /// A departure follows the owner's feed and keeps its receipt holder through retirement, which closes the UI
    /// relay before the owner can finish recording an answer already on the wire.
    package func run<Operation: AccountOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void
    ) async -> TicketedRun {
        let departingOwner: AccountRuntime?
        if operation is any SessionEndingOperation {
            guard let runtime = await owner.runtime() else {
                return TicketedRun(end: .notOwned, receipt: nil)
            }
            departingOwner = runtime
        } else {
            departingOwner = nil
        }
        let end = await follow(operation, ticket: ticket, responder: responder, progress: progress, commits: departingOwner?.feed ?? feed)
        guard case .ended(.succeeded) = end else {
            return TicketedRun(end: end, receipt: nil)
        }
        let receipts = if let departingOwner { departingOwner.receipts } else { await owner.runtime()?.receipts }
        return TicketedRun(end: end, receipt: receipts?.take(for: ticket.trace))
    }

    /// Cancels the intent `ticket` names in the owner (IntentControl's withdraw): it is removed while nothing it sent can
    /// have taken effect (parked at its authentication step, or queued behind another intent of its lane, which the
    /// engine never started), and left as it is otherwise.
    package func withdraw(_ ticket: OperationTicket) async -> OperationWithdrawal {
        guard let runtime = await owner.runtime() else {
            return .notOwned
        }
        let control = IntentControl(kinds: runtime.kinds)
        do throws(OwnerWriteFailure) {
            let outcome = try await owner.write { txn throws(StoreFailure) in try control.withdraw(ticket.id, in: &txn) }
            switch outcome {
            case .cancelled: return .removed
            case .bytesFrozen, .attemptInFlight, .alreadySettled, .notThisBuild: return .tooLate
            case .noRow: return .noIntent
            }
        } catch {
            switch error {
            case .notOwned: return .notOwned
            case .store(let failure): return .failed(failure)
            }
        }
    }

    /// Inserts `operation`'s intent under `ticket` and follows it to its end.
    private func follow<Operation: AccountOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void,
        commits: ChangeFeed
    ) async -> OwnerOperationEnd {
        if case .notRecorded(let end) = await record(operation, ticket: ticket) {
            return end
        }
        return await follow(Operation.self, ticket: ticket, responder: responder, progress: progress, commits: commits)
    }

    /// Writes `operation`'s intent under `ticket` in the owner and nothing else: the record of a confirmed act, which a
    /// caller makes before work that may be cancelled, then follows (`follow(_:ticket:responder:)`).
    package func record<Operation: AccountOperation>(_ operation: Operation, ticket: OperationTicket) async -> OperationIntentRecord {
        let id = ticket.id
        guard let runtime = await owner.runtime() else {
            return .notRecorded(.notOwned)
        }
        guard !Task.isCancelled else {
            return .notRecorded(.interrupted(.held(.notWritten)))
        }
        let creator = IntentCreator(kinds: runtime.kinds)
        let intent = NewIntent<AccountOperationKind<Operation>>(
            id: id, payload: AccountOperationPayload(operation), key: IdempotencyKey(kind: Operation.kindID, natural: id.bytes),
            source: .command(.ui), dependencies: [], trace: ticket.trace)
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                _ = try creator.insert(intent, in: &txn)
            }
        } catch {
            return .notRecorded(Self.end(of: error))
        }
        return .recorded
    }

    /// Follows the recorded intent `ticket` names, of `Operation`, to its end, answering its authentication through
    /// `responder`; a failed or restricted one is removed once its end was read.
    package func follow<Operation: AccountOperation>(_ kind: Operation.Type, ticket: OperationTicket, responder: any UIAResponder) async -> OwnerOperationEnd {
        await follow(kind, ticket: ticket, responder: responder, progress: { _ in }, commits: feed)
    }

    /// `follow(_:ticket:responder:)`, telling `progress` every change of where the row stands.
    private func follow<Operation: AccountOperation>(
        _ kind: Operation.Type, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void,
        commits: ChangeFeed
    ) async -> OwnerOperationEnd {
        let id = ticket.id
        guard let runtime = await owner.runtime() else {
            return .notOwned
        }
        let control = IntentControl(kinds: runtime.kinds)
        let end = await follow(id, responder: responder, progress: ProgressReport(progress), commits: commits) { snapshot throws(StoreFailure) -> UIAChallenge? in
            guard case .found(let payload) = try IntentRecords.payload(of: id, as: AccountOperationKind<Operation>.self, in: snapshot),
                case .awaitingUser(let challenge) = payload.authentication
            else {
                return nil
            }
            return challenge
        } answer: { reply throws(OwnerWriteFailure) in
            try await owner.write { txn throws(StoreFailure) in
                switch reply {
                case .cancel:
                    _ = try control.cancel(id, in: &txn)
                case .submit(let attempt):
                    let amended = try control.amend(id, as: AccountOperationKind<Operation>.self, in: &txn) { payload in
                        guard case .awaitingUser = payload.authentication else {
                            return payload
                        }
                        return payload.with(.submitting(attempt))
                    }
                    if case .applied = amended {
                        _ = try control.reopen(id, in: &txn)
                    }
                }
            }
        }
        switch end {
        case .ended(.failed), .ended(.parked(.accountRestricted)):
            await discard(id, control: control)
        default:
            break
        }
        return end
    }

    /// Runs an intent of `Kind`, which never asks the user, to its end: `payload` under the ID `id` the caller chose (the
    /// profile photo names its staged picture by it), inserted by the owner's writer and followed through the feed as
    /// `run(_:responder:)` follows an account operation, a failed or restricted one removed once its end was read.
    /// Nothing is written to the owner after the insert, so `notOwned` means the intent was never written; an
    /// `interrupted` end other than `.held(.notWritten)`, a park other than `accountRestricted` and an unreadable store
    /// may leave it live in the owner, where it resumes with `payload` (the profile photo keeps its staged picture).
    package func run<Kind: IntentKind>(_ kind: Kind.Type, id: IntentID, payload: Kind.Payload) async -> OwnerOperationEnd {
        guard let runtime = await owner.runtime() else {
            return .notOwned
        }
        guard !Task.isCancelled else {
            return .interrupted(.held(.notWritten))
        }
        let creator = IntentCreator(kinds: runtime.kinds)
        let intent = NewIntent<Kind>(
            id: id, payload: payload, key: IdempotencyKey(kind: Kind.id, natural: id.bytes), source: .command(.ui), dependencies: [],
            trace: TraceID.random())
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                _ = try creator.insert(intent, in: &txn)
            }
        } catch {
            return Self.end(of: error)
        }
        let end = await follow(id, responder: NoUserAnswers()) { _ throws(StoreFailure) -> UIAChallenge? in nil } answer: { _ throws(OwnerWriteFailure) in }
        switch end {
        case .ended(.failed), .ended(.parked(.accountRestricted)):
            await discard(id, control: IntentControl(kinds: runtime.kinds))
        default:
            break
        }
        return end
    }

    /// Removes the failed intent `id`, or one a restriction parked, once its end was read for the user (EI 1.34, C54;
    /// CR-W12-72): the settings show the reason and offer no Retry (another attempt is a new operation with what the user
    /// enters then), so a failed or restricted head left in `.serial(.accountSecurity)` would hold every later account
    /// and identity operation behind it, and a restricted one would be sent again by the owner's restriction release
    /// long after the user saw it refused. A removal that cannot be written now is logged; the head then waits for the
    /// next cancel as any failed head does.
    private func discard(_ id: IntentID, control: IntentControl) async {
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                _ = try control.dismiss(id, in: &txn)
            }
        } catch {
            Log.ui.error("a failed account operation could not be removed: \(cases: error)")
        }
    }

    /// Follows intent `id` until it ends: `challenge` reads the challenge it parked with, and `answer` applies the
    /// user's reply to it in the owner.
    ///
    /// Every challenge the intent parks with is asked, an identical one after a submitted answer included (a second
    /// wrong password, a browser step the server has not confirmed yet), so the sheet never waits on a request it
    /// already answered. A challenge the sheet can never finish (`InteractiveAuthPrompt.impasse`) is not asked: the
    /// intent is cancelled and the run ends `authenticationUnavailable`. A browser step's Continue in Browser opens its
    /// page through the opener and asks again for Done; when Done was answered and the server still lists the same
    /// stage, the step is asked again as `unconfirmed`.
    package func follow(
        _ id: IntentID, responder: any UIAResponder, challenge: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> UIAChallenge?,
        answer: @escaping @Sendable (InteractiveAuthReply) async throws(OwnerWriteFailure) -> Void
    ) async -> OwnerOperationEnd {
        await follow(id, responder: responder, progress: ProgressReport { _ in }, commits: feed, challenge: challenge, answer: answer)
    }

    /// `follow(_:responder:challenge:answer:)`, telling `progress` where the intent stands after every commit read.
    private func follow(
        _ id: IntentID, responder: any UIAResponder, progress: ProgressReport, commits: ChangeFeed,
        challenge: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> UIAChallenge?,
        answer: @escaping @Sendable (InteractiveAuthReply) async throws(OwnerWriteFailure) -> Void
    ) async -> OwnerOperationEnd {
        var cancelled: UIAChallenge?
        var replied = InteractiveAuthReplyRecord.none
        var finishedInBrowser: BrowserStage?
        while !Task.isCancelled {
            let skipped = cancelled
            let reading = await CommitWait.until(feed: commits) { () async -> IntentReading? in
                let reading = await read(id, challenge: challenge)
                switch reading {
                case .running(let place):
                    progress.tell(place)
                    return nil
                case .waitingForUser(let parked) where parked == skipped:
                    return nil
                case .waitingForUser:
                    progress.tell(.awaitingUser)
                    return reading
                case .ended, .unreadable:
                    return reading
                }
            }
            switch reading {
            case .none:
                return await interruption(of: id, replied: replied, challenge: challenge)
            case .some(.running):
                continue
            case .some(.ended(.succeeded)) where replied == .cancelled:
                return .ended(.cancelled)
            case .some(.ended(let end)):
                return .ended(end)
            case .some(.unreadable(let failure)):
                return .storeUnreadable(failure)
            case .some(.waitingForUser(let parked)):
                let prompt = InteractiveAuthPrompt(challenge: parked, context: context)
                let asked = Self.request(of: prompt, afterDoneIn: finishedInBrowser)
                let answered: PromptAnswer
                if let impasse = prompt.impasse {
                    answered = .impasse(impasse)
                } else {
                    answered = await ask(prompt, request: asked, responder: responder)
                }
                guard !Task.isCancelled else {
                    return await interruption(of: id, replied: replied, challenge: challenge)
                }
                let reply: InteractiveAuthReply
                switch answered {
                case .reply(let made): reply = made
                case .impasse: reply = .cancel
                }
                finishedInBrowser = Self.browserStage(finishedBy: reply, request: asked)
                if case .cancel = reply {
                    replied = .cancelled
                    cancelled = parked
                }
                do throws(OwnerWriteFailure) {
                    try await answer(reply)
                } catch {
                    return Self.end(of: error)
                }
                if case .impasse(let impasse) = answered {
                    return .ended(.authenticationUnavailable(impasse))
                }
            }
        }
        return await interruption(of: id, replied: replied, challenge: challenge)
    }

    /// Asks `request` of `prompt` through `responder` until the user's answers make a reply: Continue in Browser opens
    /// the page through the opener and asks for Done, an answer that does not fit asks again, and a challenge the
    /// sheet cannot finish ends with its impasse.
    private func ask(_ prompt: InteractiveAuthPrompt, request: UIAStageRequest, responder: any UIAResponder) async -> PromptAnswer {
        var request = request
        while true {
            switch prompt.reply(to: await responder.respond(to: request)) {
            case .reply(let made):
                return .reply(made)
            case .askAgain(let again):
                request = again
            case .openPage(let url, let opened):
                await opener.open(url)
                request = opened
            case .end(let impasse):
                return .impasse(impasse)
            }
        }
    }

    /// The request `prompt` shows: a browser step whose Done was the last answer, for the same stage, is shown
    /// `unconfirmed`, since the server still lists it.
    private static func request(of prompt: InteractiveAuthPrompt, afterDoneIn finished: BrowserStage?) -> UIAStageRequest {
        let request = prompt.request
        guard case .completeInBrowser(_, let stage) = request.step, stage == finished else {
            return request
        }
        return request.with(browser: .unconfirmed)
    }

    /// The browser stage `reply` finished: the stage of `request` when the reply resubmits with the session alone
    /// after a browser step, otherwise none.
    private static func browserStage(finishedBy reply: InteractiveAuthReply, request: UIAStageRequest) -> BrowserStage? {
        guard case .submit(let attempt) = reply, case .sessionOnly = attempt.auth.stage, case .completeInBrowser(_, let stage) = request.step else {
            return nil
        }
        return stage
    }

    /// How intent `id` stands once the run's task was cancelled, read after the cancellation: an ended intent's end,
    /// otherwise how far its request got. An intent whose payload holds the server's challenge waits for the user (that
    /// challenge answered its latest request, and nothing goes out until the user answers), and one with a live row
    /// ahead of it in its lane was never started; any other unfinished intent heads its lane, and the engine may have
    /// sent its request.
    private func interruption(
        of id: IntentID, replied: InteractiveAuthReplyRecord, challenge: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> UIAChallenge?
    ) async -> OwnerOperationEnd {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> OwnerOperationEnd in
                guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                    return replied == .cancelled ? .ended(.cancelled) : .ended(.succeeded)
                }
                if let end = Self.end(of: header) {
                    return replied == .cancelled && end == .succeeded ? .ended(.cancelled) : .ended(end)
                }
                if try challenge(snapshot) != nil {
                    return .interrupted(.held(.awaitingUser))
                }
                switch try IntentRecords.lanePlace(of: header, in: snapshot) {
                case .queued: return .interrupted(.held(.queued))
                case .head: return .interrupted(.mayHaveLeft)
                }
            }.value
        } catch {
            Log.ui.error("an interrupted operation could not be read: \(cases: error)")
            return .storeUnreadable(error)
        }
    }

    /// The end of an intent whose row is `header`, or none while it is unfinished (pending, awaiting its observation,
    /// or parked for the user's authentication or with a reason this build cannot read).
    private static func end(of header: IntentHeader) -> OperationIntentEnd? {
        switch header.state {
        case .pending, .awaitingObservation:
            return nil
        case .succeeded:
            return .succeeded
        case .cancelled:
            return .cancelled
        case .failed:
            switch header.terminalReason {
            case .known(.cancelled): return .cancelled
            case .known(let reason): return .failed(reason, said: header.refusalWords)
            case .absent, .unreadable: return .failed(.localFault)
            }
        case .parked:
            switch header.parkReason {
            case .known(.interactiveAuthRequired), .absent, .unreadable: return nil
            case .known(let reason): return .parked(reason)
            }
        }
    }

    /// Where intent `id` stands now; a row that is gone reads as succeeded (a succeeded row is deleted in its recording
    /// transaction), which `follow` corrects to cancelled when the user cancelled.
    private func read(_ id: IntentID, challenge: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> UIAChallenge?) async -> IntentReading {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> IntentReading in
                guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                    return .ended(.succeeded)
                }
                if let end = Self.end(of: header) {
                    return .ended(end)
                }
                guard case .parked = header.state, case .known(.interactiveAuthRequired) = header.parkReason, let parked = try challenge(snapshot) else {
                    switch try IntentRecords.lanePlace(of: header, in: snapshot) {
                    case .queued: return .running(.queued)
                    case .head: return .running(.inFlight)
                    }
                }
                return .waitingForUser(parked)
            }.value
        } catch {
            Log.ui.error("an operation could not be read: \(cases: error)")
            return .unreadable(error)
        }
    }

    /// The end of a write that did not happen.
    private static func end(of failure: OwnerWriteFailure) -> OwnerOperationEnd {
        switch failure {
        case .notOwned: .notOwned
        case .store(let failure): .storeUnreadable(failure)
        }
    }
}

/// What the user last replied to a followed intent's authentication: a cancelled intent's row may be deleted with its
/// cancellation, so a row that is gone after the user cancelled means cancelled, not succeeded. A challenge the sheet
/// could not finish is cancelled the same way.
private enum InteractiveAuthReplyRecord: Sendable, Equatable {
    /// No cancellation was replied.
    case none
    /// The user cancelled.
    case cancelled
}

/// What the sheet made of a parked challenge.
private enum PromptAnswer: Sendable {
    /// The reply to apply.
    case reply(InteractiveAuthReply)
    /// The challenge can never be finished from the sheet: the intent is cancelled and the run ends with this reason.
    case impasse(UIAImpasse)
}

/// Where a followed intent stands.
private enum IntentReading: Sendable, Equatable {
    /// It runs: queued behind its lane, or heading it.
    case running(OperationProgress)
    /// It waits for the user's answer to this challenge.
    case waitingForUser(UIAChallenge)
    /// It ended.
    case ended(OperationIntentEnd)
    /// The store could not be read.
    case unreadable(StoreFailure)
}

/// The responder of an intent that never parks for the user: a question it is asked anyway is cancelled.
private struct NoUserAnswers: UIAResponder {
    /// Cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}

/// Tells a run's progress to its listener, each change once.
private final class ProgressReport: Sendable {
    /// The listener.
    private let listener: @Sendable (OperationProgress) -> Void
    /// The progress told last.
    private let told = Mutex<OperationProgress?>(nil)

    /// A report to `listener`.
    init(_ listener: @escaping @Sendable (OperationProgress) -> Void) {
        self.listener = listener
    }

    /// Tells `progress` unless it was the last told.
    func tell(_ progress: OperationProgress) {
        let changed = told.withLock { told -> Bool in
            guard told != progress else {
                return false
            }
            told = progress
            return true
        }
        if changed {
            listener(progress)
        }
    }
}
