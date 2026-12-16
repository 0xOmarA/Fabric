package import FabricAccount
package import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
package import FabricUI
internal import Foundation
internal import os
internal import Synchronization

/// The asks waiting in Settings › Agents (agent access 4.7): every open step of the signed-in accounts, read from
/// `agent.sqlite` with the display the agent sealed for it under the account's sealing key, and the person's answer,
/// recorded with its MAC through the grant writer so the agent acts on it (an Allow runs the agent's allow check and
/// submits the step's command; Don't Allow ends it refused). A step whose display does not open (another Mac's key, a
/// damaged row, an older agent's step with none) is listed with a line saying so, and can still be refused.
///
/// ```swift
/// let steps = await approvals.pendingSteps(accounts: listed)
/// _ = await approvals.answerStep(steps[0].id, account: key, allow: true)    // the row's terms, as drawn
/// ```
extension AgentApprovals {
    /// The open steps of `accounts`, oldest first.
    package func pendingSteps(accounts: [RegisteredAccount]) async -> [AgentPendingStep] {
        let rows: [OpenStepDisplay]
        do {
            rows = try await agentStore.openStepDisplays()
        } catch {
            Log.ui.error("the open agent steps could not be read: \(cases: error)")
            return []
        }
        let users = Dictionary(accounts.map { ($0.key, $0.userId.rawValue) }, uniquingKeysWith: { first, _ in first })
        return rows.compactMap { row in
            guard let account = row.account, let user = users[account] else {
                return nil
            }
            return Self.pending(row, account: account, user: user, sealing: sealing)
        }
    }

    /// The answer to the ask `step` of `account`, named as the card drew it (`AgentPendingStep.id`, the step row's
    /// `StepAnswerTerms` as text): Allow or Don't Allow, recorded with its MAC over those terms while that row still waits,
    /// so it answers the row the person was shown and no other row stored later under the same step id. An ask the app
    /// withdrew, one that lapsed or one already answered records nothing and says which, since the card can still show
    /// an ask the app withdrew a moment before the click.
    package func answerStep(_ step: String, account: AccountKey, allow: Bool) async -> AgentAskAnswer {
        guard let terms = StepAnswerTerms(text: step), terms.account == account else {
            return .failed
        }
        let outcome = Mutex<StepAnswerOutcome?>(nil)
        let agentStore = agentStore
        let written = await write { writer throws(GrantWriteFailure) in
            do throws(StoreFailure) {
                let answered = try await writer.answer(allow ? .allowed : .refused, to: terms, steps: agentStore)
                outcome.withLock { $0 = answered }
            } catch {
                throw .storage
            }
        }
        guard written == .kept, let answered = outcome.withLock({ $0 }) else {
            return .failed
        }
        switch answered {
        case .recorded: return .kept
        case .notWaiting(.withdrawn): return .ended(.withdrawn)
        case .notWaiting(.lapsed): return .ended(.lapsed)
        case .notWaiting(.answered): return .ended(.answered)
        case .unknown: return .failed
        }
    }

    /// One step as the card shows it: its display opened under `account`'s keyring, or the unreadable line. Its id is
    /// the row's answer terms as text, so the answer names exactly the row drawn; a row whose terms do not decode is
    /// named by its step id alone, which no answer accepts.
    static func pending(_ row: OpenStepDisplay, account: AccountKey, user: String, sealing: any AccountSealingSource) -> AgentPendingStep {
        let id = row.terms?.text ?? Hexadecimal.encode(row.step)
        let lapses = Date(timeIntervalSince1970: TimeInterval(row.expiresAt.milliseconds) / 1_000)
        let keys = AccessKeyring(account: account, source: sealing)
        guard let sealed = row.display, let plaintext = try? keys.unseal(sealed, column: .stepDisplay, rowKey: Array(Hexadecimal.encode(row.step).utf8)),
            let document = try? JSONDocument.parse(plaintext), let display = try? StepDisplay(json: document.root)
        else {
            return AgentPendingStep(id: id, account: account.rawValue, sentence: nil, rows: [], stepLine: nil, lapses: lapses)
        }
        var lines = display.step.rows.map { row in AgentStepLine(label: Self.label(row.label), value: Self.value(row.value)) }
        lines += display.preview.map { row in AgentStepLine(label: row.label, value: Self.value(row.value)) }
        return AgentPendingStep(
            id: id, account: account.rawValue, sentence: display.sentence(account: user), rows: lines, stepLine: display.stepLine, lapses: lapses)
    }

    /// A step row's label in words.
    static func label(_ label: StepRowLabel) -> String {
        switch label {
        case .person: "Person"
        case .conversation: "Conversation"
        case .file: "File"
        case .folder: "Folder"
        case .to: "To"
        case .device: "Device"
        case .invitedBy: "Invited by"
        }
    }

    /// A step row's value as text, escaped and capped as other values from outside Fabric are.
    static func value(_ value: StepRowValue) -> String {
        switch value {
        case .user(let user): SheetText.name(user.rawValue)
        case .room(let room): SheetText.name(room.rawValue)
        case .data(let text): SheetText.name(text)
        }
    }

    /// A preview row's value as text.
    static func value(_ value: StepDisplayValue) -> String {
        switch value {
        case .person(let user): SheetText.name(user.rawValue)
        case .conversation(let room): SheetText.name(room.rawValue)
        case .text(let text): text
        }
    }
}
