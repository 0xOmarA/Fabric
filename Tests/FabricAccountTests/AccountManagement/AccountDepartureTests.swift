import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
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
        let departure = AccountDeparture(account: account, runner: runner, journal: journal)

        // Act
        let outcome = await departure.depart(DeactivateAccountOperation(erasure: .eraseContent), consent: consent, responder: CancellingResponder())

        // Assert
        #expect(outcome == .journalEntered(.loggingOut(.stoppingOwners)))
        #expect(runner.ran == [DeactivateAccountOperation.kindID])
        #expect(journal.entries == [JournalEntryRecord(account: account, consent: consent)])
    }

    /// An operation that did not succeed (a refusal, the user's cancellation, a park for something else, an
    /// account not owned here) leaves the account as it is: the journal is never entered.
    @Test func unsuccessfulOperationsNeverEnterTheJournal() async throws {
        // Arrange
        let account = try Self.account
        let ends: [OwnerOperationEnd] = [
            .ended(.failed(.rejected(try ErrorCode("M_FORBIDDEN")))), .ended(.cancelled), .ended(.parked(.signedOut)), .notOwned,
        ]
        let journal = RecordingJournal(stage: .loggingOut(.stoppingOwners))
        let consent = DestructiveConsent(confirming: .account(account))

        // Act
        var outcomes: [DepartureOutcome] = []
        for end in ends {
            let departure = AccountDeparture(account: account, runner: ScriptedRunner(end: end), journal: journal)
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
        let departure = AccountDeparture(account: account, runner: runner, journal: journal)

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
        let departure = AccountDeparture(account: account, runner: ScriptedRunner(end: .ended(.succeeded)), journal: journal)

        // Act
        let outcome = await departure.depart(
            LogoutAllOperation(), consent: DestructiveConsent(confirming: .account(account)), responder: CancellingResponder())

        // Assert
        #expect(outcome == .journalNotEntered(.notSignedIn(.unknown(UnrecognizedStage(code: 99, detail: nil)))))
        #expect(journal.entries.count == 1)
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
