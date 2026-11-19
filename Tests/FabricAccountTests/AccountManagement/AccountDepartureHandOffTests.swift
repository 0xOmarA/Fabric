import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The hand-off race of EI 1.34 "Account departure" over the real registry: the server's 2xx kills the token, so the
/// engine may never record the success (the owner yields, or the coordinator retires the store on the dead token
/// first). The departure watches the registry through `RegistrySessionWatch`, woken by the registry's own
/// `accountsChanged` on the loopback signals, and enters the production journal when the server destroyed the device
/// after a request that can take effect may have left; a device removed while nothing that can take effect had left is
/// not the departure. Every step is a registry read or write and the runners are driven by the test, so no clock is
/// involved: `RegistryScene` holds one registry and no account store.
@Suite(.scratchDirectory)
struct AccountDepartureHandOffTests {
    /// The runner is still waiting on an intent whose request may be out, its success never recorded, when the
    /// coordinator retires the store on the dead token: the departure enters the journal with the consent and says the
    /// success is unconfirmed, the registry holds the journal's first step, and the stranded runner is cancelled.
    @Test func aRevocationWhileTheRequestMayHaveLeftEntersTheJournalUnconfirmed() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let runner = StrandedRunner(interrupted: .mayHaveLeft)
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(stage == .loggingOut(.stoppingOwners))
        #expect(runner.wasCancelled)
    }

    /// Another device or an administrator removes this device while the operation's intent cannot have sent anything
    /// that takes effect (not yet written, parked for the user's answer to the server's challenge, or queued behind
    /// another account operation): the departure enters nothing and reports the session ended elsewhere, the registry
    /// keeps the retirement, and the runner is cancelled, so the user is never told that the account was deactivated
    /// or every session signed out.
    @Test(arguments: [OperationHold.notWritten, .awaitingUser, .queued])
    func aDeviceRemovedWhileTheIntentCouldNotHaveTakenEffectEndsElsewhereWithoutTheJournal(hold: OperationHold)
        async throws
    {
        // Arrange
        let scene = try await RegistryScene.make()
        let runner = StrandedRunner(interrupted: .held(hold))
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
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
    /// departure, unconfirmed, and the departure cancels the watch it no longer needs.
    @Test func aResendParkedSignedOutOnARevokedDeviceEntersTheJournalUnconfirmed() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let registry = scene.registry
        let account = scene.account
        let runner = ActingRunner(end: .ended(.parked(.signedOut))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(stage == .loggingOut(.stoppingOwners))
        #expect(watch.wasCancelled)
    }

    /// The server refuses the operation for good after the device was removed elsewhere (a refusal answers a request
    /// the server did not carry out; one sent after a success would carry a dead token): with the runner ending first,
    /// the departure enters nothing, reports the session ended elsewhere and leaves the retirement in the registry.
    @Test func aRefusalEndingTheRunAfterTheDeviceWasRemovedEndsElsewhereWithoutTheJournal() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let registry = scene.registry
        let account = scene.account
        let runner = ActingRunner(end: .ended(.failed(.rejected(try ErrorCode("M_FORBIDDEN"))))) {
            _ = try? await AccountRetirement(registry: registry).retire(account, reason: .deviceRevoked(.hardLogout))
        }
        let watch = HeldBackSessionWatch(registry: registry, signals: scene.signals)
        let departure = scene.departure(runner: runner, session: watch)

        // Act
        let outcome = await departure.depart(
            DeactivateAccountOperation(erasure: .keepContent), consent: scene.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .sessionEndedElsewhere(.retired(.deviceRevoked(.hardLogout))))
        #expect(stage == .retired(.deviceRevoked(.hardLogout)))
        #expect(watch.wasCancelled)
    }

    /// A soft logout while the operation runs keeps the device on the server: the intent's `signedOut` park is not a
    /// departure, the journal is not entered, and the registry keeps the soft logout.
    @Test func aSoftLogoutDuringTheRunStaysWithTheRunnersEnd() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let registry = scene.registry
        let account = scene.account
        let runner = ActingRunner(end: .ended(.parked(.signedOut))) {
            guard case .found(let row) = try? await registry.account(account) else {
                return
            }
            _ = try? await registry.transition(account, from: row.sequence, to: .softLoggedOut(.serverRequested))
        }
        let departure = scene.departure(runner: runner)

        // Act
        let outcome = await departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        let stage = try await scene.stage()

        // Assert
        #expect(outcome == .stayed(.ended(.parked(.signedOut))))
        #expect(stage == .softLoggedOut(.serverRequested))
    }

    /// A retirement for another reason than the server's (the custody check found a copied store) while the operation
    /// runs ends the wait without entering the journal: the retired-session sheet takes over, the registry keeps that
    /// reason, and the runner is cancelled.
    @Test func aRetirementForACopiedStoreDuringTheRunEndsElsewhereWithItsReason() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let runner = StrandedRunner(interrupted: .mayHaveLeft)
        let departure = scene.departure(runner: runner)

        // Act
        async let outcome = departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .copiedFromAnotherMac)
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .sessionEndedElsewhere(.retired(.copiedFromAnotherMac)))
        #expect(stage == .retired(.copiedFromAnotherMac))
        #expect(runner.wasCancelled)
    }

    /// A departure asked for an account whose device the server already destroyed sends nothing: no operation runs, the
    /// refusal names how the session ended, and the registry row is exactly as the retirement left it.
    @Test func aDepartureForAnAccountWhoseDeviceWasAlreadyRevokedRunsNothingAndNamesTheEnd() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        let retired = try await scene.row()
        let runner = ScriptedRunner(end: .ended(.succeeded))
        let departure = scene.departure(runner: runner)

        // Act
        let outcome = await departure.depart(LogoutAllOperation(), consent: scene.consent, responder: CancellingResponder())
        let after = try await scene.row()

        // Assert
        #expect(outcome == .refused(.sessionAlreadyEnded(.retired(.deviceRevoked(.hardLogout)))))
        #expect(runner.ran.isEmpty)
        #expect(after == retired)
        #expect(after.stage == .retired(.deviceRevoked(.hardLogout)))
    }
}

/// The order EI 1.34's hand-off race takes on a loaded Mac, forced (the integration test
/// `deactivationFromSettingsThroughThePasswordStageEntersTheJournal` met it once): the deactivation's request is out,
/// the server ended the session, and either the owner records the success before the registry shows the session's end,
/// or another request carrying the dead token has the end recorded first and the success is recorded after it.
extension AccountDepartureHandOffTests {
    /// The success recorded before or after the session's end reached the registry: either way the departure enters the
    /// journal confirmed. Before, a success recorded after the end was taken for a request that "may have left": the
    /// person who deactivated their account was told the server didn't confirm it.
    @Test(arguments: AnswerOrder.allCases)
    func aSuccessIsConfirmedWhicheverOfItAndTheSessionsEndArrivesFirst(_ order: AnswerOrder) async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let time = ManualTimeSource()
        let runner = LateRecordingRunner()
        let departure = scene.departure(
            runner: runner, session: RegistrySessionWatch(registry: scene.registry, signals: scene.signals), time: time.timeSource)

        // Act
        async let outcome = departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        if order == .beforeTheSessionEnded {
            runner.recordSuccess()
        }
        _ = try? await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        if order == .afterTheSessionEnded, await Self.firstReaction(of: time, runner) == .waitsForTheAnswer {
            runner.recordSuccess()
        }
        let ended = await outcome
        let stage = try await scene.stage()

        // Assert
        #expect(ended == .journalEntered(.loggingOut(.stoppingOwners), .notReported))
        #expect(stage == .loggingOut(.stoppingOwners))
    }

    /// The session ended while the request was out and the success is never recorded (the owner yielded, or the store
    /// was retired first): once `answerGrace` passed the run is cancelled and the departure enters the journal
    /// unconfirmed, as before, so a departure never waits for an answer that will not come.
    @Test func anInFlightSuccessNeverRecordedIsUnconfirmedOnceTheGracePassed() async throws {
        // Arrange
        let scene = try await RegistryScene.make()
        let time = ManualTimeSource()
        let runner = LateRecordingRunner()
        let departure = scene.departure(
            runner: runner, session: RegistrySessionWatch(registry: scene.registry, signals: scene.signals), time: time.timeSource)

        // Act
        async let outcome = departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: scene.consent, responder: CancellingResponder())
        await runner.started()
        _ = try await AccountRetirement(registry: scene.registry).retire(scene.account, reason: .deviceRevoked(.hardLogout))
        let reaction = await Self.firstReaction(of: time, runner)
        if reaction == .waitsForTheAnswer {
            await time.advance(by: AccountDeparture.answerGrace)
        }
        let ended = await outcome

        // Assert
        #expect(reaction == .waitsForTheAnswer)
        #expect(ended == .journalEnteredUnconfirmed(.loggingOut(.stoppingOwners)))
        #expect(runner.wasCancelled)
    }

    /// How the departure first reacts to the session's end while the run's request is out: it waits on the clock for
    /// the run's own answer, or it cancels the run.
    static func firstReaction(of time: ManualTimeSource, _ runner: LateRecordingRunner) async -> DepartureReaction {
        await withTaskGroup(of: DepartureReaction.self) { group in
            group.addTask {
                await time.continuous.sleepers(atLeast: 1)
                return .waitsForTheAnswer
            }
            group.addTask {
                await runner.cancelled()
                return .cancelsTheRun
            }
            let first = await group.next() ?? .cancelsTheRun
            group.cancelAll()
            return first
        }
    }
}

/// Which of the run's success and the session's end reaches the departure first.
enum AnswerOrder: CaseIterable, Sendable {
    /// The owner records the success, then the registry shows the session's end.
    case beforeTheSessionEnded
    /// The registry shows the session's end, then the owner records the success.
    case afterTheSessionEnded
}

/// The departure's first reaction to the session's end while the run's request is out.
enum DepartureReaction: Sendable, Equatable {
    /// It sleeps on the clock, waiting for the run's own answer.
    case waitsForTheAnswer
    /// It cancels the run.
    case cancelsTheRun
}

/// A runner whose request is out (it reports `inFlight`) and whose success the owner records only when the test says
/// (`recordSuccess()`); cancelled before that, it answers as `OwnerOperations` does with its request out, `mayHaveLeft`.
final class LateRecordingRunner: DepartureRunner {
    /// Yields once when the operation started.
    private let starts: AsyncStream<Void>
    /// The continuation of `starts`.
    private let start: AsyncStream<Void>.Continuation
    /// Yields once the owner recorded the success.
    private let records: AsyncStream<Void>
    /// The continuation of `records`.
    private let record: AsyncStream<Void>.Continuation
    /// Yields once the run was cancelled before the success was recorded.
    private let cancellations: AsyncStream<Void>
    /// The continuation of `cancellations`.
    private let cancellation: AsyncStream<Void>.Continuation
    /// Whether the run ended by cancellation.
    private let cancelledFlag = Mutex(false)

    /// A runner that has not started.
    init() {
        (starts, start) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (records, record) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (cancellations, cancellation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Whether the run ended by its task's cancellation.
    var wasCancelled: Bool {
        cancelledFlag.withLock { $0 }
    }

    /// Returns once the operation started.
    func started() async {
        for await _ in starts {
            return
        }
    }

    /// Returns once the run was cancelled, or when the calling task is cancelled.
    func cancelled() async {
        for await _ in cancellations {
            return
        }
    }

    /// The owner records the run's success.
    func recordSuccess() {
        record.yield()
    }

    /// Reports the request out, then answers its success once recorded, or `mayHaveLeft` once cancelled before that.
    func run<Operation: AccountOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void
    ) async -> TicketedRun {
        progress(.inFlight)
        start.yield()
        for await _ in records {
            return TicketedRun(end: .ended(.succeeded), receipt: nil)
        }
        cancelledFlag.withLock { $0 = true }
        cancellation.yield()
        return TicketedRun(end: .interrupted(.mayHaveLeft), receipt: nil)
    }

    /// `run(_:ticket:responder:progress:)` under a new ticket.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        await run(operation, ticket: OperationTicket.random(), responder: responder, progress: { _ in }).end
    }

    /// The request may be out: too late to withdraw.
    func withdraw(_ ticket: OperationTicket) async -> OperationWithdrawal {
        .tooLate
    }
}
