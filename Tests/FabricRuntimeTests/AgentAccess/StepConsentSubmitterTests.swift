import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricWork
import Synchronization
import Testing

/// `StepConsentSubmitter` (agent access 4.7): it records the Allow, and submits only an allowed step of a
/// `needsConsent` kind that passes `StepAllowCheck`, with that step's own `CommandID`, its `.agentAccess` origin and the
/// consent the production rule names; a step the agent submits only has its answer recorded; a damaged body or a step
/// of another account is refused before anything is recorded.
struct StepConsentSubmitterTests {
    /// The client.
    private static let client = ClientKey(sha256Digest: Array(repeating: 7, count: 32))
    /// Alice's account.
    private static let account = try! AccountKey("11111111111111111111111111111111")

    /// A step row of `id` on `account` in `state`.
    private static func row(_ id: StepID, account: AccountKey = account, state: StepState = .pending, command: CommandID) -> AccessStepRow {
        AccessStepRow(
            id: id, client: client, account: account, kind: try! StepKindName("probe_step"), tool: try! CommandTag("step_probe"),
            arguments: try! ArgumentDigest(bytes: Array(repeating: 3, count: 32)), command: command, state: state, body: SealedStepBody(bytes: []),
            expiresAt: ServerInstant(milliseconds: 1))
    }

    /// The body of a step whose command `command` of kind `kind` is submitted by `submitter`.
    private static func body(command: CommandID, kind: String, submitter: StepSubmitter) throws -> StepBody {
        let step = try FabricStep(
            kind: StepKindName("probe_step"), template: StepTemplate("{client} wants to sign out a device."), slots: [.client],
            rows: [StepRow(label: .device, value: .data("DEVICE"))], preparedCommand: .shown, confirm: .delete, confirmStyle: .destructive)
        let origin = AgentAccessOrigin(client: client, tool: try CommandTag("step_probe"), arguments: try ArgumentDigest(bytes: Array(repeating: 3, count: 32)))
        let submission = StepSubmission(
            command: StepCommand(id: command, kind: CommandKindID(kind), payloadVersion: try PayloadVersion(1), lane: .independent, origin: origin, payload: ["device": "DEVICE"]),
            actionClass: .security, submitter: submitter, room: nil)
        return StepBody(step: step, action: .submit(submission), activationTokenHash: Array(repeating: 1, count: 32))
    }

    /// A submitter over doubles holding `opened`, with the client's grant as `grant`.
    private static func submitter(_ opened: OpenedStep, grant: StepGrantLookup, doubles: SubmitterDoubles) -> StepConsentSubmitter {
        StepConsentSubmitter(
            answers: doubles.answers, steps: FixedAppSteps(step: opened), grants: FixedGrant(lookup: grant), consents: DeviceConsentRule(),
            inbox: doubles.inbox)
    }

    /// The grant of a client allowed to act in `security`.
    private static let securityGrant = StepGrantLookup.granted(StepGrantView(scope: .readAndSend, consentedClasses: [.read, .security], generation: 1))

    /// An allowed step of a `needsConsent` kind is recorded, then submitted once with its own `CommandID`, its origin
    /// and the consent the rule names.
    @Test func consentedKindIsSubmittedWithItsOwnIdentityOriginAndConsent() async throws {
        // Arrange
        let id = StepID.random()
        let command = CommandID.random()
        let body = try Self.body(command: command, kind: "test.consented", submitter: .app)
        let doubles = SubmitterDoubles()
        let submitter = Self.submitter(OpenedStep(row: Self.row(id, command: command), body: .opened(body)), grant: Self.securityGrant, doubles: doubles)

        // Act
        let outcome = try await submitter.allow(StepAnswerTerms(row: Self.row(id, command: command)))

        // Assert
        guard case .submit(let submission) = body.action else {
            Issue.record("the body has no command")
            return
        }
        #expect(outcome == .submitted(command))
        #expect(doubles.answers.recorded == [RecordedAnswer(step: id, answer: .allowed)])
        #expect(doubles.inbox.submitted.map(\.command.id) == [command])
        #expect(doubles.inbox.submitted.first?.command.origin == .agentAccess(submission.command.origin))
        #expect(doubles.inbox.submitted.first?.command.payload == submission.command.payload)
        #expect(doubles.inbox.submitted.first?.consent == DestructiveConsent(confirming: .account(Self.account)))
    }

    /// A step of a kind the agent submits only has its answer recorded; nothing is submitted.
    @Test func agentSubmittedKindOnlyRecordsTheAnswer() async throws {
        // Arrange
        let id = StepID.random()
        let command = CommandID.random()
        let doubles = SubmitterDoubles()
        let submitter = Self.submitter(
            OpenedStep(row: Self.row(id, command: command), body: .opened(try Self.body(command: command, kind: "test.probe", submitter: .agent))),
            grant: Self.securityGrant, doubles: doubles)

        // Act
        let outcome = try await submitter.allow(StepAnswerTerms(row: Self.row(id, command: command)))

        // Assert
        #expect(outcome == .answerRecorded)
        #expect(doubles.answers.recorded == [RecordedAnswer(step: id, answer: .allowed)])
        #expect(doubles.inbox.submitted.isEmpty)
    }

    /// After revocation, or for a step already withdrawn, the allow check fails and no consent is built or submitted.
    @Test(arguments: ["revoked", "withdrawn"])
    func stepThatFailsTheAllowCheckSubmitsNothing(case kind: String) async throws {
        // Arrange
        let id = StepID.random()
        let command = CommandID.random()
        let doubles = SubmitterDoubles()
        let state: StepState = kind == "withdrawn" ? .withdrawn : .pending
        let grant: StepGrantLookup = kind == "revoked" ? .notGranted : Self.securityGrant
        let submitter = Self.submitter(
            OpenedStep(row: Self.row(id, state: state, command: command), body: .opened(try Self.body(command: command, kind: "test.consented", submitter: .app))),
            grant: grant, doubles: doubles)

        // Act
        let outcome = try await submitter.allow(StepAnswerTerms(row: Self.row(id, command: command)))

        // Assert
        #expect(outcome == .withdrawn(kind == "revoked" ? .accessRevoked : .notAllowed(.withdrawn)))
        #expect(doubles.inbox.submitted.isEmpty)
    }

    /// A body that did not open with its own binding, or a step of another account, is refused as damaged before
    /// anything is recorded or submitted.
    @Test func damagedOrForeignStepIsRefusedBeforeAnythingIsRecorded() async throws {
        // Arrange
        let id = StepID.random()
        let command = CommandID.random()
        let other = try AccountKey("22222222222222222222222222222222")
        let doubles = SubmitterDoubles()
        let damaged = Self.submitter(OpenedStep(row: Self.row(id, command: command), body: .damaged), grant: Self.securityGrant, doubles: doubles)
        let foreign = Self.submitter(
            OpenedStep(row: Self.row(id, account: other, command: command), body: .opened(try Self.body(command: command, kind: "test.consented", submitter: .app))),
            grant: Self.securityGrant, doubles: doubles)

        // Act
        let failures = [await Self.failure { () throws(StepConsentFailure) in try await damaged.allow(StepAnswerTerms(row: Self.row(id, command: command))) },
            await Self.failure { () throws(StepConsentFailure) in try await foreign.allow(StepAnswerTerms(row: Self.row(id, command: command))) }]

        // Assert
        #expect(failures == [.damaged, .damaged])
        #expect(doubles.answers.recorded.isEmpty)
        #expect(doubles.inbox.submitted.isEmpty)
    }

    /// An Allow names the step row the sheet showed (P-1): when the row under that step id is no longer that one (stored
    /// again with other arguments after the shown one went), the Allow is `changed`, and nothing is recorded or
    /// submitted.
    @Test func allowOfARowThatChangedSinceItWasShownRecordsNothing() async throws {
        // Arrange
        let id = StepID.random()
        let command = CommandID.random()
        let doubles = SubmitterDoubles()
        let shown = StepAnswerTerms(row: Self.row(id, command: command))
        let stored = Self.row(id, command: command)
        let replaced = AccessStepRow(
            id: stored.id, client: stored.client, account: stored.account, kind: stored.kind, tool: stored.tool,
            arguments: try ArgumentDigest(bytes: Array(repeating: 0xEE, count: 32)), command: stored.command, state: stored.state, body: stored.body,
            expiresAt: stored.expiresAt)
        let submitter = Self.submitter(
            OpenedStep(row: replaced, body: .opened(try Self.body(command: command, kind: "test.consented", submitter: .app))), grant: Self.securityGrant,
            doubles: doubles)

        // Act
        let failure = await Self.failure { () throws(StepConsentFailure) in try await submitter.allow(shown) }

        // Assert
        #expect(failure == .changed)
        #expect(doubles.answers.recorded.isEmpty)
        #expect(doubles.inbox.submitted.isEmpty)
    }

    /// The failure `work` throws, or `nil`.
    private static func failure(_ work: () async throws(StepConsentFailure) -> StepConsentOutcome) async -> StepConsentFailure? {
        do {
            _ = try await work()
            return nil
        } catch {
            return error
        }
    }
}

/// One recorded answer.
private struct RecordedAnswer: Equatable {
    /// The step.
    let step: StepID
    /// The answer.
    let answer: StepAnswer
}

/// One submission with its consent.
private struct ConsentedCommand {
    /// The command.
    let command: Command
    /// The consent.
    let consent: DestructiveConsent
}

/// The recording doubles of one test.
private struct SubmitterDoubles {
    /// The answers.
    let answers = RecordingAnswers()
    /// The inbox.
    let inbox = RecordingInbox()
}

/// Answers recorded in memory.
private final class RecordingAnswers: StepAnswerRecording {
    /// The answers.
    private let answers = Mutex<[RecordedAnswer]>([])

    /// Records the answer.
    func record(_ answer: StepAnswer, to terms: StepAnswerTerms) async throws(StoreFailure) {
        answers.withLock { $0.append(RecordedAnswer(step: terms.step, answer: answer)) }
    }

    /// The answers recorded.
    var recorded: [RecordedAnswer] {
        answers.withLock { $0 }
    }
}

/// An inbox recording each command with its consent.
private final class RecordingInbox: ConsentedSubmission {
    /// The submissions.
    private let commands = Mutex<[ConsentedCommand]>([])

    /// Records the command.
    func submit(_ command: Command, consent: DestructiveConsent, on account: AccountKey) async throws(CommandSubmitFailure) -> CommandReceipt {
        commands.withLock { $0.append(ConsentedCommand(command: command, consent: consent)) }
        return CommandReceipt(id: command.id, placement: .appended(InboxSequence(value: 1)))
    }

    /// The submissions.
    var submitted: [ConsentedCommand] {
        commands.withLock { $0 }
    }
}

/// One step the app reads.
private struct FixedAppSteps: AppStepReading {
    /// The step.
    let step: OpenedStep

    /// The step when the id matches.
    func step(_ id: StepID) async throws(StoreFailure) -> OpenedStep? {
        step.row.id == id ? step : nil
    }
}

/// One grant lookup for every client.
private struct FixedGrant: StepGrantReading {
    /// The lookup.
    let lookup: StepGrantLookup

    /// The lookup.
    func grant(of client: ClientKey, on account: AccountKey) async -> StepGrantLookup {
        lookup
    }

    /// Every room is visible.
    func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool {
        true
    }
}

/// A consent rule that names the account for the consented test kind and nothing for any other.
private struct DeviceConsentRule: StepConsentRule {
    /// The account's subject for `test.consented`.
    func subject(for command: StepCommand, on account: AccountKey) -> DestructiveSubject? {
        command.kind == CommandKindID("test.consented") ? .account(account) : nil
    }
}
