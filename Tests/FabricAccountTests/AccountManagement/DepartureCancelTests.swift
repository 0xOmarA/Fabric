import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The user's Cancel of a departure and what a departure reports (EI 1.34 "Account departure", CR-W14-25): the
/// departure's intent is withdrawn in the owner before its run is cancelled, a row the cancel removed reads as cancelled
/// and never as the success a vanished row otherwise means, its progress is published, and the deactivation's request
/// carries `erase` only from v1.10 and keeps the identity server it names.
struct DepartureCancelTests {
    /// A departure queued behind another operation is cancelled: the runner's progress reaches the departure, the
    /// withdrawal removes the intent before the run is cancelled, and the run's answer after the cancellation (a row
    /// that is gone, which reads as succeeded) becomes a cancelled departure that never enters the journal.
    @Test func aRowTheUserCancelRemovedReadsCancelledAndNeverEntersTheJournal() async throws {
        // Arrange
        let account = try AccountDepartureTests.account
        let runner = WithdrawableRunner(withdrawal: .removed, endOnceCancelled: .ended(.succeeded))
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession(), time: ManualTimeSource().timeSource)
        let seen = ProgressLog()
        let consent = DestructiveConsent(confirming: .account(account))
        async let outcome = departure.depart(LogoutAllOperation(), consent: consent, responder: CancellingResponder()) { seen.append($0) }
        await runner.queued()

        // Act
        let cancelled = await departure.cancel()
        let ended = await outcome

        // Assert
        #expect(cancelled == .removed)
        #expect(ended == .stayed(.ended(.cancelled)))
        #expect(journal.entries.isEmpty)
        #expect(seen.values == [.notWritten, .queued])
        #expect(runner.withdrawn.count == 1)
        #expect(runner.withdrawn == runner.tickets)
    }

    /// A cancel that comes too late (the request may already have left) leaves the run's own end: the departure answers
    /// how the run ended after its cancellation, and the user is told the cancel came too late.
    @Test func aCancelTooLateLeavesTheRunsOwnEnd() async throws {
        // Arrange
        let account = try AccountDepartureTests.account
        let runner = WithdrawableRunner(withdrawal: .tooLate, endOnceCancelled: .interrupted(.mayHaveLeft))
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession(), time: ManualTimeSource().timeSource)
        let consent = DestructiveConsent(confirming: .account(account))
        async let outcome = departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: CancellingResponder())
        await runner.queued()

        // Act
        let cancelled = await departure.cancel()
        let ended = await outcome

        // Assert
        #expect(cancelled == .tooLate)
        #expect(ended == .stayed(.interrupted(.mayHaveLeft)))
        #expect(journal.entries.isEmpty)
    }

    /// A run that ended while its intent was still queued (the sheet stopped waiting some other way) leaves the intent;
    /// the outcome sheet's Cancel Request withdraws that same intent afterwards. Before any departure there is nothing
    /// to cancel.
    @Test func cancelRequestAfterARunEndedQueuedWithdrawsItsIntent() async throws {
        // Arrange
        let account = try AccountDepartureTests.account
        let runner = WithdrawableRunner(withdrawal: .removed, endOnceCancelled: .interrupted(.held(.queued)), endsAtOnce: true)
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession(), time: ManualTimeSource().timeSource)
        let consent = DestructiveConsent(confirming: .account(account))

        // Act
        let early = await departure.cancel()
        let ended = await departure.depart(LogoutAllOperation(), consent: consent, responder: CancellingResponder())
        let request = await departure.cancel()

        // Assert
        #expect(early == .nothingToCancel)
        #expect(ended == .stayed(.interrupted(.held(.queued))))
        #expect(request == .removed)
        #expect(runner.withdrawn == runner.tickets)
        #expect(runner.tickets.count == 1)
    }

    /// A cancel that raced the intent's insert finds no row (`noIntent`), and the run, cancelled, ends with its intent
    /// written and still queued or parked: the departure withdraws that intent again, so it never sends later, and the
    /// departure reads as cancelled when the second withdrawal removed it or found no row.
    @Test(arguments: [
        RaceCase(hold: .queued, second: .removed),
        RaceCase(hold: .awaitingUser, second: .removed),
        RaceCase(hold: .queued, second: .noIntent),
    ])
    func aCancelThatRacedTheInsertWithdrawsTheWrittenIntentAgain(_ race: RaceCase) async throws {
        // Arrange
        let account = try AccountDepartureTests.account
        let runner = WithdrawableRunner(withdrawals: [.noIntent, race.second], endOnceCancelled: .interrupted(.held(race.hold)))
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession(), time: ManualTimeSource().timeSource)
        let consent = DestructiveConsent(confirming: .account(account))
        async let outcome = departure.depart(LogoutAllOperation(), consent: consent, responder: CancellingResponder())
        await runner.queued()

        // Act
        let cancelled = await departure.cancel()
        let ended = await outcome

        // Assert
        #expect(cancelled == .nothingToCancel)
        #expect(ended == .stayed(.ended(.cancelled)))
        #expect(runner.withdrawn.count == 2)
        #expect(runner.withdrawn == runner.tickets + runner.tickets)
        #expect(journal.entries.isEmpty)
    }

    /// The second withdrawal of a raced cancel comes too late (the engine took the intent up between the run's end and
    /// the withdrawal): its request may have left, so the departure answers `mayHaveLeft`, never cancelled; an owner that
    /// could not withdraw it (`notOwned`, a failed transaction) leaves the run's own end, the intent still held.
    @Test(arguments: [
        LateCase(second: .tooLate, ended: .stayed(.interrupted(.mayHaveLeft))),
        LateCase(second: .notOwned, ended: .stayed(.interrupted(.held(.queued)))),
        LateCase(second: .failed(.busy), ended: .stayed(.interrupted(.held(.queued)))),
    ])
    func aSecondWithdrawalThatFailsToRemoveTheRacedIntentNeverReadsCancelled(_ late: LateCase) async throws {
        // Arrange
        let account = try AccountDepartureTests.account
        let runner = WithdrawableRunner(withdrawals: [.noIntent, late.second], endOnceCancelled: .interrupted(.held(.queued)))
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let departure = AccountDeparture(account: account, runner: runner, journal: journal, session: StandingSession(), time: ManualTimeSource().timeSource)
        let consent = DestructiveConsent(confirming: .account(account))
        async let outcome = departure.depart(DeactivateAccountOperation(erasure: .keepContent), consent: consent, responder: CancellingResponder())
        await runner.queued()

        // Act
        _ = await departure.cancel()
        let ended = await outcome

        // Assert
        #expect(ended == late.ended)
        #expect(runner.withdrawn.count == 2)
        #expect(journal.entries.isEmpty)
    }

    /// The receipts holder keeps at most `capacity` receipts, dropping the oldest, and a receipt is taken once.
    @Test func operationReceiptsKeepAtMostTheirCapacityAndAreTakenOnce() {
        // Arrange
        let receipts = OperationReceipts()
        let traces = (0..<(OperationReceipts.capacity + 3)).map { _ in TraceID.random() }

        // Act
        for trace in traces {
            receipts.record(.identityServerUnbind(.noSupport), for: trace)
        }
        let held = receipts.count
        let oldest = receipts.take(for: traces[0])
        let newest = receipts.take(for: traces[traces.count - 1])
        let again = receipts.take(for: traces[traces.count - 1])

        // Assert
        #expect(held == OperationReceipts.capacity)
        #expect(oldest == nil)
        #expect(newest == .identityServerUnbind(.noSupport))
        #expect(again == nil)
        #expect(receipts.count == OperationReceipts.capacity - 1)
    }

    /// Erasing is withheld by a server before v1.10 and permitted from it; keeping the content is permitted on both; the
    /// named identity server survives the intent's JSON form, and an older payload without one reads as the remembered.
    @Test func erasingNeedsV110AndTheIdentityServerSurvivesThePayload() throws {
        // Arrange
        let older = ServerFactsExamples.policy(versions: ["v1.9"])
        let modern = ServerFactsExamples.policy(versions: ["v1.10"])
        let named = DeactivateAccountOperation(erasure: .eraseContent, identityServer: .named("id.example.org"))
        let keeping = DeactivateAccountOperation(erasure: .keepContent)

        // Act
        let permissions = [named.permission(under: older), named.permission(under: modern), keeping.permission(under: older)]
        let decoded = try DeactivateAccountOperation(json: try JSONDocument.parse(named.jsonValue().encoded()).root)
        let legacy = try DeactivateAccountOperation(json: try JSONDocument.parse(Array(#"{"erasure":"keepContent"}"#.utf8)).root)

        // Assert
        #expect(permissions == [.withheld(.specVersion(MatrixVersion(major: 1, minor: 10))), .permitted, .permitted])
        #expect(decoded == named)
        #expect(legacy == keeping)
        #expect(legacy.identityServer == .remembered)
    }
}

/// A runner whose run reports its intent queued, then waits until it is cancelled and answers `endOnceCancelled`; its
/// withdrawals answer `withdrawal`, or the scripted `withdrawals` in order (the last one again once they ran out). With
/// `endsAtOnce` the run answers `endOnceCancelled` right after reporting.
final class WithdrawableRunner: DepartureRunner {
    /// What the withdrawals answer, in order; the last one answers every later withdrawal too.
    private let withdrawals: [OperationWithdrawal]
    /// What the run answers once cancelled (or at once).
    private let endOnceCancelled: OwnerOperationEnd
    /// Whether the run answers at once.
    private let endsAtOnce: Bool
    /// Yields once the run reported its intent queued.
    private let queuedSignals: AsyncStream<Void>
    /// The continuation of `queuedSignals`.
    private let queuedSignal: AsyncStream<Void>.Continuation
    /// Never yields; its iteration ends with the task's cancellation.
    private let pending: AsyncStream<Void>
    /// Kept so `pending` never finishes by itself.
    private let held: AsyncStream<Void>.Continuation
    /// The tickets run and withdrawn.
    private let state = Mutex(TicketLog())

    /// A runner answering every withdrawal with `withdrawal` and its run with `endOnceCancelled`.
    convenience init(withdrawal: OperationWithdrawal, endOnceCancelled: OwnerOperationEnd, endsAtOnce: Bool = false) {
        self.init(withdrawals: [withdrawal], endOnceCancelled: endOnceCancelled, endsAtOnce: endsAtOnce)
    }

    /// A runner answering its withdrawals with `withdrawals` in order and its run with `endOnceCancelled`.
    init(withdrawals: [OperationWithdrawal], endOnceCancelled: OwnerOperationEnd, endsAtOnce: Bool = false) {
        self.withdrawals = withdrawals
        self.endOnceCancelled = endOnceCancelled
        self.endsAtOnce = endsAtOnce
        (queuedSignals, queuedSignal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (pending, held) = AsyncStream.makeStream(of: Void.self)
    }

    /// The tickets run, in order.
    var tickets: [OperationTicket] {
        state.withLock { $0.run }
    }

    /// The tickets withdrawn, in order.
    var withdrawn: [OperationTicket] {
        state.withLock { $0.withdrawn }
    }

    /// Returns once the run reported its intent queued.
    func queued() async {
        for await _ in queuedSignals {
            return
        }
    }

    /// Never asked: departures run with a ticket.
    func run<Operation: AccountOperation>(_ operation: Operation, responder: any UIAResponder) async -> OwnerOperationEnd {
        .ended(.failed(.localFault))
    }

    /// Reports the intent queued, then waits for the cancellation (unless it ends at once).
    func run<Operation: AccountOperation>(
        _ operation: Operation, ticket: OperationTicket, responder: any UIAResponder, progress: @escaping @Sendable (OperationProgress) -> Void
    ) async -> TicketedRun {
        state.withLock { $0.run.append(ticket) }
        progress(.queued)
        queuedSignal.yield()
        if !endsAtOnce {
            for await _ in pending {}
        }
        return TicketedRun(end: endOnceCancelled, receipt: nil)
    }

    /// Records the withdrawal and answers the next scripted one (the last one once they ran out; `noIntent` with none).
    func withdraw(_ ticket: OperationTicket) async -> OperationWithdrawal {
        let index = state.withLock { log -> Int in
            log.withdrawn.append(ticket)
            return log.withdrawn.count - 1
        }
        if withdrawals.indices.contains(index) {
            return withdrawals[index]
        }
        return withdrawals.last ?? .noIntent
    }
}

/// A raced cancel's case: where the cancelled run left its intent, and what the second withdrawal answers.
struct RaceCase: Sendable, CustomTestStringConvertible {
    /// Where the run's intent stood when the run ended.
    let hold: OperationHold
    /// What the second withdrawal answers.
    let second: OperationWithdrawal

    /// The case's name in the test report.
    var testDescription: String {
        "\(hold), then \(second)"
    }
}

/// A raced cancel whose second withdrawal did not remove the intent, and what the departure answers then.
struct LateCase: Sendable, CustomTestStringConvertible {
    /// What the second withdrawal answers.
    let second: OperationWithdrawal
    /// What the departure answers.
    let ended: DepartureOutcome

    /// The case's name in the test report.
    var testDescription: String {
        "then \(second)"
    }
}

/// The tickets a runner ran and withdrew.
private struct TicketLog: Sendable {
    /// Run, in order.
    var run: [OperationTicket] = []
    /// Withdrawn, in order.
    var withdrawn: [OperationTicket] = []
}

/// The progress a departure told, in order.
final class ProgressLog: Sendable {
    /// The values.
    private let state = Mutex<[OperationProgress]>([])

    /// The values, in order.
    var values: [OperationProgress] {
        state.withLock { $0 }
    }

    /// Records `progress`.
    func append(_ progress: OperationProgress) {
        state.withLock { $0.append(progress) }
    }
}
