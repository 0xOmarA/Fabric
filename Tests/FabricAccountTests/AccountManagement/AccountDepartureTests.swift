import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Synchronization
import Testing

/// The hand-off of a session-ending operation to the logout journal (EI 3.1: deactivation "followed by the logout
/// journal", `logout_all` "offered in account settings with consent"): the journal is entered with the same consent
/// only after the operation succeeded, and a consent for something else sends nothing.
struct AccountDepartureTests {
    /// The departing account.
    static var account: AccountKey {
        get throws { try AccountKey("0123456789abcdef0123456789abcdef") }
    }

    /// A deactivation that succeeded enters the journal for the account with the confirmation's consent, and the
    /// departure reports the stage the journal answered.
    @Test func succeededDeactivationEntersTheJournalWithTheSameConsent() async throws {
        // Arrange
        let account = try Self.account
        let runner = ScriptedRunner(end: .ended(.succeeded))
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let consent = DestructiveConsent(confirming: .account(account))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession())

        // Act
        let outcome = await departure.depart(DeactivateAccountOperation(erasure: .eraseContent), consent: consent, responder: CancellingResponder())

        // Assert
        #expect(outcome == .journalEntered(.loggingOut(.stoppingOwners)))
        #expect(runner.ran == [DeactivateAccountOperation.kindID])
        #expect(journal.entries == [JournalEntryRecord(account: account, consent: consent)])
    }

    /// An operation that did not succeed (a refusal, the user's cancellation, a park for something else, an
    /// account not owned here, a cancelled departure) leaves the account as it is while its session exists: the
    /// journal is never entered.
    @Test func unsuccessfulOperationsNeverEnterTheJournal() async throws {
        // Arrange
        let account = try Self.account
        let ends: [OwnerOperationEnd] = [
            .ended(.failed(.rejected(try ErrorCode("M_FORBIDDEN")))), .ended(.cancelled), .ended(.parked(.signedOut)), .notOwned,
            .interrupted(.mayHaveLeft),
        ]
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let consent = DestructiveConsent(confirming: .account(account))

        // Act
        var outcomes: [DepartureOutcome] = []
        for end in ends {
            let departure = AccountDeparture(account: account, runner: ScriptedRunner(end: end), journal: journal, session: StandingSession())
            outcomes.append(await departure.depart(LogoutAllOperation(), consent: consent, responder: CancellingResponder()))
        }

        // Assert
        #expect(outcomes == ends.map(DepartureOutcome.stayed))
        #expect(journal.entries.isEmpty)
    }

    /// A consent for another account (or another subject) sends nothing at all: the server never deactivates an
    /// account whose local data the consent does not cover.
    @Test func consentForAnotherSubjectSendsNothing() async throws {
        // Arrange
        let account = try Self.account
        let other = try AccountKey("ffffffffffffffffffffffffffffffff")
        let runner = ScriptedRunner(end: .ended(.succeeded))
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession())

        // Act
        let wrongAccount = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: DestructiveConsent(confirming: .account(other)), responder: CancellingResponder())
        let wrongSubject = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: DestructiveConsent(confirming: .keyBackup(account)),
            responder: CancellingResponder())

        // Assert
        #expect(wrongAccount == .refused(.consentForAnotherSubject))
        #expect(wrongSubject == .refused(.consentForAnotherSubject))
        #expect(runner.ran.isEmpty)
        #expect(journal.entries.isEmpty)
    }

    /// When the server ended the session but the journal cannot be entered, the departure says so with the
    /// journal's typed failure.
    @Test func journalRefusalAfterSuccessIsReported() async throws {
        // Arrange
        let account = try Self.account
        let journal = RecordingJournal(failure: .notSignedIn(.unknown(UnrecognizedStage(code: 99, detail: nil))))
        let departure = AccountDeparture(account: account, runner: ScriptedRunner(end: .ended(.succeeded)), journal: journal, session: StandingSession())

        // Act
        let outcome = await departure.depart(
            LogoutAllOperation(), consent: DestructiveConsent(confirming: .account(account)), responder: CancellingResponder())

        // Assert
        #expect(outcome == .journalNotEntered(.notSignedIn(.unknown(UnrecognizedStage(code: 99, detail: nil)))))
        #expect(journal.entries.count == 1)
    }
}


/// The hand-off race of EI 1.34 "Account departure": the server's 2xx kills the token, so the engine may never record
/// the success (the owner yields, or the coordinator retires the store on the dead token first). The departure watches
/// the real registry through `RegistrySessionWatch`, woken by the registry's own `accountsChanged`, and enters the real
/// journal when the server destroyed the device after a request that can take effect may have left; a device removed
/// while nothing that can take effect had left is not the departure.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct AccountDepartureRaceTests {
    /// The runner is still waiting on an intent whose request may be out, its success never recorded, when the
    /// coordinator retires the store on the dead token: the departure enters the journal with the consent and says the
    /// success is unconfirmed, and the stranded runner is cancelled.
    @Test func storeRetiredWhileTheRequestMayBeOutEntersTheJournalUnconfirmed() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let runner = StrandedRunner(interrupted: .mayHaveLeft)
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.fixture.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.fixture.account, reason: .deviceRevoked(.hardLogout))
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(stage == .loggingOut(.stoppingOwners))
        #expect(runner.wasCancelled)
    }

    /// Another device or an administrator removes this device while the operation's intent cannot have sent anything
    /// that takes effect (not yet written, parked for the user's answer to the server's challenge, or queued behind
    /// another account operation): the departure enters nothing and reports the session ended elsewhere, so the user
    /// is never told that the account was deactivated or every session signed out.
    @Test(arguments: [OperationHold.notWritten, .awaitingUser, .queued])
    func deviceRemovedWhileNothingCouldTakeEffectEntersNothing(hold: OperationHold) async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let runner = StrandedRunner(interrupted: .held(hold))
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.fixture.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.fixture.account, reason: .deviceRevoked(.hardLogout))
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(runner.wasCancelled)
    }

    /// After a handover the next owner resends the request with the dead token: the coordinator records the server's
    /// revocation and the intent parks `signedOut`. The watch holds its wake-up back, so the runner always ends first and
    /// the departure must read the registry itself after that end: the device destroyed after a possible send is the
    /// departure, unconfirmed.
    @Test func resendParkedSignedOutAfterTheServerRevokedTheDeviceEntersTheJournalUnconfirmed() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let registry = scene.registry
        let account = scene.fixture.account
        let runner = ActingRunner(end: .ended(.parked(.signedOut))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.fixture.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(stage == .loggingOut(.stoppingOwners))
        #expect(watch.wasCancelled)
    }

    /// The server refuses the operation for good after the device was removed elsewhere (a refusal answers a request
    /// the server did not carry out; one sent after a success would carry a dead token): with the runner ending first,
    /// the departure enters nothing and reports the session ended elsewhere.
    @Test func refusalAfterTheDeviceWasRemovedEntersNothing() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let registry = scene.registry
        let account = scene.fixture.account
        let runner = ActingRunner(end: .ended(.failed(.rejected(try ErrorCode("M_FORBIDDEN"))))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.fixture.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(watch.wasCancelled)
    }

    /// The account's server withholds the operation (an OAuth server deactivates on its account page) and the device
    /// was removed elsewhere meanwhile: the withheld request was never sent, so the departure enters nothing and reports
    /// the session ended elsewhere instead of a deactivation that may have happened.
    @Test func withheldOperationAfterTheDeviceWasRemovedEntersNothing() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let registry = scene.registry
        let account = scene.fixture.account
        let runner = ActingRunner(end: .ended(.failed(.notPermittedByServer))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.fixture.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
    }

    /// A soft logout while the operation runs keeps the device on the server: the intent's `signedOut` park is not a
    /// departure, and the journal is not entered.
    @Test func softLogoutWhileTheOperationRunsLeavesTheAccount() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let registry = scene.registry
        let account = scene.fixture.account
        let runner = ActingRunner(end: .ended(.parked(.signedOut))) {
            guard case .found(let row) = try? await registry.account(account) else {
                return
            }
            _ = try? await registry.transition(account, from: row.sequence, to: .softLoggedOut(.serverRequested))
        }
        let departure = scene.departure(runner: runner)

        // Act
        let outcome = await departure.depart(LogoutAllOperation(), consent: scene.fixture.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .stayed(.ended(.parked(.signedOut))))
        #expect(stage == .softLoggedOut(.serverRequested))
    }

    /// A retirement for another reason than the server's (the custody check found a copied store) while the operation
    /// runs ends the wait without entering the journal: the retired-session sheet takes over.
    @Test func retirementForAnotherReasonWhileTheOperationRunsLeavesTheAccount() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        let runner = StrandedRunner(interrupted: .mayHaveLeft)
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.fixture.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.fixture.account, reason: .copiedFromAnotherMac)
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .sessionEndedElsewhere(.retired(.copiedFromAnotherMac)))
        #expect(stage == .retired(.copiedFromAnotherMac))
        #expect(runner.wasCancelled)
    }

    /// A departure asked for an account whose device the server already destroyed sends nothing: no operation runs, and
    /// the refusal names how the session ended.
    @Test func departureAfterTheSessionEndedSendsNothing() async throws {
        // Arrange
        let scene = try await DepartureScene.make()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.fixture.account, reason: .deviceRevoked(.hardLogout))
        let runner = ScriptedRunner(end: .ended(.succeeded))
        let departure = scene.departure(runner: runner)

        // Act
        let outcome = await departure.depart(LogoutAllOperation(), consent: scene.fixture.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .refused(.sessionAlreadyEnded(.retired(.deviceRevoked(.hardLogout)))))
        #expect(runner.ran.isEmpty)
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
    }
}

/// A journal fixture whose registry posts its transitions to this process's subscribers, as the production loopback
/// does, with the departure's session watch and journal over that registry.
struct DepartureScene {
    /// The bound store, the keychain and the journal's doubles.
    let fixture: JournalFixture
    /// The registry, opened as the app over the loopback signals.
    let registry: AccountRegistry
    /// The loopback signals.
    let signals: LoopbackTestSignals

    /// A scene with an `active` account.
    static func make() async throws -> DepartureScene {
        let fixture = try await JournalFixture.make()
        let signals = LoopbackTestSignals()
        let registry = try await AccountRegistry.open(fixture.custody.paths, writer: .app, profile: .host, signals: signals)
        return DepartureScene(fixture: fixture, registry: registry, signals: signals)
    }

    /// The departure of the account through `runner`, with the production session watch and journal.
    func departure(runner: any AccountOperationRunner) -> AccountDeparture {
        departure(runner: runner, session: RegistrySessionWatch(registry: registry, signals: signals))
    }

    /// The departure of the account through `runner`, watching the session through `session`, with the production
    /// journal.
    func departure(runner: any AccountOperationRunner, session: any SessionWatch) -> AccountDeparture {
        AccountDeparture(account: fixture.account, runner: runner, journal: fixture.journal(registry: registry, signals: signals), session: session)
    }

    /// The account's registry stage.
    func stage() async throws -> AccountStage {
        try await fixture.custody.registryRow(registry).stage
    }
}

/// Process signals that deliver every post to this process's subscribers, as `LoopbackSignals` does in a process.
final class LoopbackTestSignals: ProcessSignals {
    /// The subscribers' continuations.
    private let subscribers = Mutex<[AsyncStream<ProcessSignal>.Continuation]>([])

    /// No subscribers yet.
    init() {}

    /// Delivers `signal` to every subscriber.
    func post(_ signal: ProcessSignal) {
        for subscriber in subscribers.withLock({ $0 }) {
            subscriber.yield(signal)
        }
    }

    /// Every later post.
    func incoming() -> AsyncStream<ProcessSignal> {
        let (stream, continuation) = AsyncStream.makeStream(of: ProcessSignal.self)
        subscribers.withLock { $0.append(continuation) }
        return stream
    }
}

/// A runner whose intent's success is never recorded: it waits like a follower on an unfinished intent until its task
/// is cancelled, then answers as `OwnerOperations.run` does then, with how far the request got.
final class StrandedRunner: AccountOperationRunner {
    /// How far the request got, answered on cancellation.
    private let interruption: OperationDelivery
    /// Yields once when the operation started.
    private let starts: AsyncStream<Void>
    /// The continuation of `starts`.
    private let start: AsyncStream<Void>.Continuation
    /// Never yields; its iteration ends with the task's cancellation.
    private let pending: AsyncStream<Void>
    /// Kept so `pending` never finishes by itself.
    private let held: AsyncStream<Void>.Continuation
    /// Whether the run ended by cancellation.
    private let cancelled = Mutex(false)

    /// A runner that has not started and answers `interrupted` with `delivery` once cancelled.
    init(interrupted delivery: OperationDelivery) {
        interruption = delivery
        (starts, start) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (pending, held) = AsyncStream.makeStream(of: Void.self)
    }

    /// Whether the run ended by its task's cancellation.
    var wasCancelled: Bool {
        cancelled.withLock { $0 }
    }

    /// Returns once the operation started.
    func started() async {
        for await _ in starts {
            return
        }
    }

    /// Starts, then waits until cancelled.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        start.yield()
        for await _ in pending {}
        cancelled.withLock { $0 = Task.isCancelled }
        return .interrupted(interruption)
    }
}

/// The production session watch with its wake-up held back: `session(of:)` reads the registry, and `sessionEnd(of:)`
/// returns only when cancelled, so a runner always ends before the watch signals and the departure must read the
/// session itself after the runner's end.
final class HeldBackSessionWatch: SessionWatch {
    /// The registry's watch.
    private let watch: RegistrySessionWatch
    /// Never yields; its iteration ends with the task's cancellation.
    private let never: AsyncStream<Void>
    /// Kept so `never` never finishes by itself.
    private let held: AsyncStream<Void>.Continuation
    /// Whether a wait ended by cancellation.
    private let cancelled = Mutex(false)

    /// The watch of `registry`, its wake-up held back.
    init(registry: AccountRegistry, signals: any ProcessSignals) {
        watch = RegistrySessionWatch(registry: registry, signals: signals)
        (never, held) = AsyncStream.makeStream(of: Void.self)
    }

    /// Whether the departure cancelled the wait (it never signalled).
    var wasCancelled: Bool {
        cancelled.withLock { $0 }
    }

    /// The registry's answer.
    func session(of account: AccountKey) async -> DeviceSessionStanding {
        await watch.session(of: account)
    }

    /// Waits until cancelled.
    func sessionEnd(of account: AccountKey) async -> DeviceSessionEnd? {
        for await _ in never {}
        cancelled.withLock { $0 = Task.isCancelled }
        return nil
    }
}

/// A runner that does `act` (what the coordinator does while the intent's request is out) and then ends as scripted.
struct ActingRunner: AccountOperationRunner {
    /// The end.
    let end: OwnerOperationEnd
    /// What happens while the request is out.
    let act: @Sendable () async -> Void

    /// A runner doing `act`, then ending with `end`.
    init(end: OwnerOperationEnd, act: @escaping @Sendable () async -> Void) {
        self.end = end
        self.act = act
    }

    /// Acts, then ends.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        await act()
        return end
    }
}

/// A session that exists for the whole run and never ends.
final class StandingSession: SessionWatch {
    /// Never yields; its iteration ends with the task's cancellation.
    private let never: AsyncStream<Void>
    /// Kept so `never` never finishes by itself.
    private let held: AsyncStream<Void>.Continuation

    /// A session that exists.
    init() {
        (never, held) = AsyncStream.makeStream(of: Void.self)
    }

    /// It exists.
    func session(of account: AccountKey) async -> DeviceSessionStanding {
        .exists
    }

    /// Waits until cancelled.
    func sessionEnd(of account: AccountKey) async -> DeviceSessionEnd? {
        for await _ in never {}
        return nil
    }
}

/// A runner that ends every operation as scripted and records which ran.
final class ScriptedRunner: AccountOperationRunner {
    /// The end of every operation.
    private let end: OwnerOperationEnd
    /// The kinds run.
    private let state = Mutex<[IntentKindID]>([])

    /// A runner ending with `end`.
    init(end: OwnerOperationEnd) {
        self.end = end
    }

    /// The kinds run so far.
    var ran: [IntentKindID] {
        state.withLock { $0 }
    }

    /// Records the kind and ends as scripted.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        state.withLock { $0.append(Operation.kindID) }
        return end
    }
}

/// One journal entry.
struct JournalEntryRecord: Equatable {
    /// The account.
    let account: AccountKey
    /// The consent given.
    let consent: DestructiveConsent
}

/// A journal that records its entries and answers as told.
final class RecordingJournal: LogoutJournalEntry {
    /// The answer.
    private let answer: Result<AccountStage, LogoutStartFailure>
    /// The entries.
    private let state = Mutex<[JournalEntryRecord]>([])

    /// A journal answering `stage`.
    init(stage: AccountStage) {
        answer = .success(stage)
    }

    /// A journal refusing with `failure`.
    init(failure: LogoutStartFailure) {
        answer = .failure(failure)
    }

    /// The entries so far.
    var entries: [JournalEntryRecord] {
        state.withLock { $0 }
    }

    /// Records the entry and answers.
    func enterJournal(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure) -> AccountStage {
        state.withLock { $0.append(JournalEntryRecord(account: account, consent: consent)) }
        return try answer.get()
    }
}

/// A sheet that cancels whatever it is asked.
struct CancellingResponder: UIAResponder {
    /// Cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}
