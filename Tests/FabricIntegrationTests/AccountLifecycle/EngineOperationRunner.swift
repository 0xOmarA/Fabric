import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Runs account operations the way the app's `OwnerOperations` runs them in the account's owner: the intent is
/// inserted by the store's writer, the engine drives it, and each time it parks for user-interactive
/// authentication the sheet (`responder`) is asked and its answer amends the parked payload and reopens the intent,
/// as `account.provideInteractiveAuth` does. A fresh engine runs for each operation and stops at its end.
///
/// The engine, the store's commit instants and the sender's coordinator run on the test's clocks (`time`), so the run
/// is tracked work and a wait for the intent's next standing fails at once when that work went idle without it,
/// instead of polling the store until a deadline.
struct EngineOperationRunner: DepartureRunner {
    /// The account's store.
    let store: E2EEStore
    /// The account-management kinds registered over `context`.
    let kinds: IntentKindRegistry
    /// The operations' context.
    let context: OperationContext
    /// The clocks the engine and the store run on: those of the sender's coordinator.
    let time: TestTimeSource

    /// A runner over a fresh store for `account`, sending through `sender` as `user` of `homeserver`, on `time`, the
    /// clocks of `sender`'s coordinator.
    static func make(
        account: AccountKey, user: UserId, homeserver: HomeserverURL, sender: any RequestSender, time: TestTimeSource
    ) async throws -> EngineOperationRunner {
        let store = try await E2EEStore.create(account: account, time: time.timeSource)
        let context = OperationContext(sender: sender, account: account, user: user, homeserver: homeserver, facts: UnrecordedServerFacts())
        var kinds = IntentKindRegistry()
        try AccountManagement.register(into: &kinds, context: context)
        return EngineOperationRunner(store: store, kinds: kinds, context: context, time: time)
    }

    /// Inserts the operation's intent and follows it to its end.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        await run(operation, ticket: OperationTicket.random(), responder: responder, progress: { _ in }).end
    }

    /// Inserts the intent of `operation` under `ticket` and follows it to its end, with the receipt its answer left. The
    /// engine runs as tracked work of `time` (`IntentEngine.runUntilQuiescent()`) and is stopped at the end, as a kill
    /// would stop it.
    func run<Operation: AccountOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void
    ) async -> TicketedRun {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
        let followed: Result<OwnerOperationEnd, any Error>
        do {
            let id = try await insert(operation, ticket: ticket)
            _ = try await engine.runUntilQuiescent()
            followed = .success(try await follow(id, as: Operation.self, responder: responder))
        } catch {
            followed = .failure(error)
        }
        await engine.stop()
        switch followed {
        case .success(let end):
            return TicketedRun(end: end, receipt: end == .ended(.succeeded) ? context.receipts.take(for: ticket.trace) : nil)
        case .failure(let error):
            Issue.record("the operation could not be followed: \(error)")
            return TicketedRun(end: .ended(.failed(.localFault)), receipt: nil)
        }
    }

    /// Cancels the intent of `ticket` in the store.
    func withdraw(_ ticket: OperationTicket) async -> OperationWithdrawal {
        let control = IntentControl(kinds: kinds)
        do {
            switch try await store.write({ txn throws(StoreFailure) in try control.withdraw(ticket.id, in: &txn) }) {
            case .cancelled: return .removed
            case .bytesFrozen, .attemptInFlight, .alreadySettled, .notThisBuild: return .tooLate
            case .noRow: return .noIntent
            }
        } catch {
            return .notOwned
        }
    }

    /// Inserts the intent of `operation` under `ticket`.
    private func insert<Operation: AccountOperation>(_ operation: Operation, ticket: OperationTicket) async throws -> IntentID {
        let creator = IntentCreator(kinds: kinds)
        let intent = NewIntent<AccountOperationKind<Operation>>(
            id: ticket.id, payload: AccountOperationPayload(operation), key: IdempotencyKey(kind: Operation.kindID, natural: ticket.id.bytes),
            source: .command(.ui), dependencies: [], trace: ticket.trace)
        try await store.write { txn throws(StoreFailure) in _ = try creator.insert(intent, in: &txn) }
        return ticket.id
    }

    /// Follows intent `id` until it ends, answering each authentication it parks for. Each standing is read now and
    /// after every commit of the store (`CommitWait.until(feed:idle:_:)`), skipping the challenge already answered; the
    /// wait fails once the engine's work is idle without a new standing (no sync engine runs here, so idle comes), and
    /// it is listed in the runner's pending waits meanwhile.
    private func follow<Operation: AccountOperation>(_ id: IntentID, as operation: Operation.Type, responder: any UIAResponder) async throws
        -> OwnerOperationEnd
    {
        var answered: UIAChallenge?
        while true {
            let skipped = answered
            let runner = self
            let reading = try await PendingWaits.shared.awaiting("\(Operation.kindID) settles") {
                () async throws(CommitWaitFailure<any Error>) -> RunnerReading in
                try await CommitWait.until(feed: runner.store.feed, idle: runner.time.activity) { () async throws -> RunnerReading? in
                    let now = try await runner.read(id, as: operation)
                    if case .waitingForUser(let challenge) = now, challenge == skipped {
                        return nil
                    }
                    return now
                }
            }
            switch reading {
            case .ended(let end):
                return .ended(end)
            case .waitingForUser(let challenge):
                let prompt = InteractiveAuthPrompt(challenge: challenge, context: context.interactiveAuth)
                guard case .reply(let reply) = prompt.reply(to: await responder.respond(to: prompt.request)) else {
                    throw OperationHarnessError.missing("the prompt asked again")
                }
                answered = challenge
                try await apply(reply, to: id, as: operation)
            }
        }
    }

    /// Applies the sheet's reply to the parked intent.
    private func apply<Operation: AccountOperation>(_ reply: InteractiveAuthReply, to id: IntentID, as operation: Operation.Type) async throws {
        let control = IntentControl(kinds: kinds)
        try await store.write { txn throws(StoreFailure) in
            switch reply {
            case .cancel:
                _ = try control.cancel(id, in: &txn)
            case .submit(let attempt):
                let amended = try control.amend(id, as: AccountOperationKind<Operation>.self, in: &txn) { payload in
                    payload.with(.submitting(attempt))
                }
                if case .applied = amended {
                    _ = try control.reopen(id, in: &txn)
                }
            }
        }
    }

    /// Where intent `id` stands, `nil` while it runs; a row that is gone succeeded.
    private func read<Operation: AccountOperation>(_ id: IntentID, as operation: Operation.Type) async throws -> RunnerReading? {
        try await store.read { txn throws(StoreFailure) -> RunnerReading? in
            guard case .found(let header) = try IntentRecords.header(of: id, in: txn) else {
                return .ended(.succeeded)
            }
            switch header.state {
            case .pending, .awaitingObservation:
                return nil
            case .succeeded:
                return .ended(.succeeded)
            case .cancelled:
                return .ended(.cancelled)
            case .failed:
                guard case .known(let reason) = header.terminalReason else {
                    return .ended(.failed(.localFault))
                }
                return .ended(.failed(reason))
            case .parked:
                guard case .known(.interactiveAuthRequired) = header.parkReason else {
                    guard case .known(let reason) = header.parkReason else {
                        return nil
                    }
                    return .ended(.parked(reason))
                }
                guard case .found(let payload) = try IntentRecords.payload(of: id, as: AccountOperationKind<Operation>.self, in: txn),
                    case .awaitingUser(let challenge) = payload.authentication
                else {
                    return nil
                }
                return .waitingForUser(challenge)
            }
        }
    }
}

/// Where a followed intent stands once it no longer runs.
enum RunnerReading: Sendable, Equatable {
    /// Parked for this challenge.
    case waitingForUser(UIAChallenge)
    /// It ended.
    case ended(OperationIntentEnd)
}

/// The sheet of a user who types `password` whenever it is asked for and cancels anything else.
struct PasswordSheet: UIAResponder {
    /// The password.
    let password: String

    /// The password for a password stage, a cancellation otherwise.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        guard case .collectPassword = request.step else {
            return .cancel
        }
        return .password(Passphrase(password))
    }
}
