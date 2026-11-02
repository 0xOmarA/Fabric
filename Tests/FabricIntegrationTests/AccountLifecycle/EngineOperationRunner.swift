import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricStore
import FabricTestHarness
import FabricWork
import Foundation
import Testing

/// Runs account operations the way the app's `OwnerOperations` runs them in the account's owner: the intent is
/// inserted by the store's writer, the engine drives it, and each time it parks for user-interactive
/// authentication the sheet (`responder`) is asked and its answer amends the parked payload and reopens the intent,
/// as `account.provideInteractiveAuth` does. A fresh engine runs for each operation and stops at its end.
struct EngineOperationRunner: AccountOperationRunner {
    /// The account's store.
    let store: E2EEStore
    /// The account-management kinds registered over `context`.
    let kinds: IntentKindRegistry
    /// The operations' context.
    let context: OperationContext

    /// A runner over a fresh store for `account`, sending through `sender` as `user` of `homeserver`.
    static func make(account: AccountKey, user: UserId, homeserver: HomeserverURL, sender: any RequestSender) async throws -> EngineOperationRunner {
        let store = try await E2EEStore.create(account: account)
        let context = OperationContext(sender: sender, account: account, user: user, homeserver: homeserver, facts: UnrecordedServerFacts())
        var kinds = IntentKindRegistry()
        try AccountManagement.register(into: &kinds, context: context)
        return EngineOperationRunner(store: store, kinds: kinds, context: context)
    }

    /// Inserts the operation's intent and follows it to its end.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        let engine = IntentEngine(writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        do {
            return try await follow(try await insert(operation), as: Operation.self, responder: responder)
        } catch {
            Issue.record("the operation could not be followed: \(error)")
            return .ended(.failed(.localFault))
        }
    }

    /// Inserts the intent of `operation`.
    private func insert<Operation: AccountOperation>(_ operation: Operation) async throws -> IntentID {
        let id = IntentID.random()
        let creator = IntentCreator(kinds: kinds)
        let intent = NewIntent<AccountOperationKind<Operation>>(
            id: id, payload: AccountOperationPayload(operation), key: IdempotencyKey(kind: Operation.kindID, natural: id.bytes),
            source: .command(.ui), dependencies: [], trace: TraceID.random())
        try await store.write { txn throws(StoreFailure) in _ = try creator.insert(intent, in: &txn) }
        return id
    }

    /// Follows intent `id` until it ends, answering each authentication it parks for.
    private func follow<Operation: AccountOperation>(_ id: IntentID, as operation: Operation.Type, responder: any UIAResponder) async throws
        -> OwnerOperationEnd
    {
        var answered: UIAChallenge?
        while true {
            let skipped = answered
            let reading = try await eventuallyFinds("\(Operation.kindID) settles", timeout: .seconds(60)) { () async throws -> RunnerReading? in
                let now = try await read(id, as: operation)
                if case .waitingForUser(let challenge) = now, challenge == skipped {
                    return nil
                }
                return now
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
