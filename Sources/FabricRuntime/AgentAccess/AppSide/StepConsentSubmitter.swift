package import FabricCore
package import FabricStore
package import FabricWork

/// Submits the allowed steps of kinds registered `needsConsent` (agent access 4.7): a kind whose engine command needs a
/// `DestructiveConsent` (EI E5, deleting a device among them) is submitted by the app, never by the agent, so no
/// agent-process code can build a consent. The step sheet's Allow (W14.9) and the app host's `answerAgentStep` line both
/// call `allow(_:)`, which keeps one path.
///
/// It records the answer as any step answer is recorded, then runs `StepAllowCheck` and, only if that passes, builds the
/// consent from the sealed command's kind under the production consent rule and submits that very command: its
/// step-derived `CommandID` and its `.agentAccess` origin with the client, tool and argument digest, exactly as the
/// gateway sealed them. So `get_operation`, `ParkedAgentWork` and the activity log see it as the agent's operation, the
/// inbox's `command_id` key refuses a second copy, and the agent, reading the answer, finds the command in the inbox and
/// marks the step done without submitting. A step of a kind the agent submits only has its answer recorded.
///
/// This file is on `scripts/consent-allowlist.txt`. Its initialiser is module-internal: the app role's
/// `AccessGrantWriter` (W12.7d) is its only builder, as it is the grant writer's, and no file of `FabricAgentAccess`,
/// `FabricAgentRole` or `FabricPlatform` names this type (lint L36, AA-L6).
///
/// ```swift
/// switch try await writer.stepConsentSubmitter.allow(StepAnswerTerms(row: shownRow)) {
/// case .submitted(let command): log(command)
/// case .answerRecorded, .withdrawn: break
/// }
/// ```
package struct StepConsentSubmitter: Sendable {
    /// Where the answer is recorded.
    private let answers: any StepAnswerRecording
    /// Where the step row and its opened body are read.
    private let steps: any AppStepReading
    /// The grants the allow check reads.
    private let grants: any StepGrantReading
    /// The consent subject each `needsConsent` kind's command needs.
    private let consents: any StepConsentRule
    /// The account's inbox, written with a consent.
    private let inbox: any ConsentedSubmission

    /// A submitter; only the app's `AccessGrantWriter` builds one (W12.7d).
    init(
        answers: any StepAnswerRecording, steps: any AppStepReading, grants: any StepGrantReading, consents: any StepConsentRule,
        inbox: any ConsentedSubmission
    ) {
        self.answers = answers
        self.steps = steps
        self.grants = grants
        self.consents = consents
        self.inbox = inbox
    }

    /// The user's Allow on the step row `shown` describes, the one the sheet showed: records it, and for a
    /// `needsConsent` kind runs the allow check and submits the sealed command with its consent. A row that no longer
    /// matches what was shown (stored again under the same step id with other arguments or another lapse) is
    /// `changed` and nothing is recorded.
    package func allow(_ shown: StepAnswerTerms) async throws(StepConsentFailure) -> StepConsentOutcome {
        let account = shown.account
        let found: OpenedStep?
        do {
            found = try await steps.step(shown.step)
        } catch {
            throw .storage
        }
        guard let opened = found else {
            throw .unknownStep
        }
        guard opened.row.account == account, case .opened(let body) = opened.body else {
            throw .damaged
        }
        guard StepAnswerTerms(row: opened.row) == shown else {
            throw .changed
        }
        do {
            try await answers.record(.allowed, to: StepAnswerTerms(row: opened.row))
        } catch {
            throw .storage
        }
        guard case .submit(let submission) = body.action, submission.submitter == .app else {
            return .answerRecorded
        }
        let checked = AllowCheckedStep(client: opened.row.client, account: account, body: body)
        let state: StepState = opened.row.state.isOpen ? .allowed : opened.row.state
        if case .withdraw(let reason) = await StepAllowCheck.verdict(for: checked, state: state, grants: grants) {
            return .withdrawn(reason)
        }
        guard let subject = consents.subject(for: submission.command, on: account) else {
            throw .noConsentRule(submission.command.kind)
        }
        let consent = DestructiveConsent(confirming: subject)
        do {
            _ = try await inbox.submit(submission.command.command, consent: consent, on: account)
        } catch {
            throw .submission(error)
        }
        return .submitted(submission.command.id)
    }
}

/// What the step-consent submitter did (agent access 4.7).
package enum StepConsentOutcome: Sendable, Hashable {
    /// The answer is recorded; the agent submits the step's command when it reads it.
    case answerRecorded
    /// The command was submitted with its consent under this identity (or the inbox already held it).
    case submitted(CommandID)
    /// The allow check failed; nothing was submitted, and the agent withdraws the step when it reads the answer.
    case withdrawn(StepWithdrawal)
}

/// Why the step-consent submitter refused (agent access 4.7).
package enum StepConsentFailure: Error, Sendable, Equatable {
    /// No step of that id.
    case unknownStep
    /// The step row under that id is not the one the person was shown: nothing was recorded.
    case changed
    /// The step's body did not open with its own associated data, or the step is another account's: "This request is
    /// damaged." with Close only.
    case damaged
    /// A store could not be read or written.
    case storage
    /// The kind is registered `needsConsent` but names no consent subject: a broken registration.
    case noConsentRule(CommandKindID)
    /// The inbox refused the command.
    case submission(CommandSubmitFailure)
}

/// A step as the app reads it (agent access 4.7): its row, and its body opened under the account's step key with the
/// row's associated data, or damaged.
package struct OpenedStep: Sendable, Hashable {
    /// The row.
    package let row: AccessStepRow
    /// The body.
    package let body: OpenedStepBody

    /// A step from its parts.
    package init(row: AccessStepRow, body: OpenedStepBody) {
        self.row = row
        self.body = body
    }
}

/// A step body as opened (agent access 4.7).
package enum OpenedStepBody: Sendable, Hashable {
    /// The body opened with its own associated data.
    case opened(StepBody)
    /// It did not: swapped in from another row, or tampered with.
    case damaged
}

/// Where the app reads a step and opens its body (agent access 4.7): `agent.sqlite`'s `access_step` row and the
/// account's step key. W12.7d backs it for the app.
package protocol AppStepReading: Sendable {
    /// The step `step`, or `nil` when there is none.
    func step(_ step: StepID) async throws(StoreFailure) -> OpenedStep?
}

/// The production consent rule (agent access 4.7, EI E5): the `DestructiveSubject` a `needsConsent` kind's command
/// destroys, or `nil` for a kind with no such rule.
package protocol StepConsentRule: Sendable {
    /// The subject `command` on `account` needs the user's consent for.
    func subject(for command: StepCommand, on account: AccountKey) -> DestructiveSubject?
}

/// The account's inbox written with a consent (agent access 4.7): the app's submitter for a destructive command.
package protocol ConsentedSubmission: Sendable {
    /// Durably records `command` with `consent` in `account`'s inbox.
    func submit(_ command: Command, consent: DestructiveConsent, on account: AccountKey) async throws(CommandSubmitFailure) -> CommandReceipt
}
