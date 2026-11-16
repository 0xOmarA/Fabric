import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// What Settings › Agents does with the asks (owner's rule: a program asks before it does what other people see): a new
/// approval asks about every kind unless the sheet turned one off, Read Only keeps every ask on, each approved app's
/// section turns one ask off or on for every grant it holds, and the ask card lists each open ask as the agent sealed it
/// and records the person's answer with its MAC.
@Suite(.scratchDirectory)
struct AgentAsksTests {
    /// The sheet's starting choice asks about every kind; Allow at Read and Send keeps the sheet's choices, Allow at
    /// Read Only keeps every ask on whatever the sheet held.
    @Test func approvalAsksAboutEverythingUnlessTurnedOff() async throws {
        // Arrange
        let sending = try await ApprovalWorld.make(publishing: AgentAnswerRulesTests.sending)
        let reading = try await ApprovalWorld.make(publishing: AgentAnswerRulesTests.sending)
        let initial = AgentApproval(
            code: "K7Q-42F", icon: .genericExecutable, title: "", lines: [], warning: nil, needsAcknowledgement: false,
            accounts: [AgentApprovalAccount(id: AgentApprovalsTests.ava.rawValue, name: "@ava:example.org")], readOnlySentence: nil,
            readAndSendSentence: nil, readOnlyTakesFiles: false, readAndSendTakesFiles: false
        ).initialChoice
        let atReadAndSend = AgentApprovalChoice(
            readAndSend: true, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, notAsked: [.renaming], understood: true)
        let atReadOnly = AgentApprovalChoice(
            readAndSend: false, accounts: [AgentApprovalsTests.ava.rawValue], includeEncrypted: true, notAsked: [.renaming], understood: true)

        // Act
        _ = await sending.approvals.allow(AgentApprovalsTests.code, atReadAndSend, accounts: [AgentApprovalsTests.ava])
        _ = await reading.approvals.allow(AgentApprovalsTests.code, atReadOnly, accounts: [AgentApprovalsTests.ava])
        let sent = try await sending.grants().map(\.body.options.asks)
        let read = try await reading.grants().map(\.body.options.asks)

        // Assert
        #expect(initial.notAsked.isEmpty)
        #expect(sent == [AskChoices(notAsked: [.renaming])])
        #expect(read == [.everything])
    }

    /// The app's section turns "Ask before renaming conversations" off for every grant the app holds, shows it off,
    /// then on again; the other options stay as they were.
    @Test func sectionTurnsOneAskOffAndOnForEveryGrant() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: AgentAnswerRulesTests.sending)
        let choice = AgentApprovalChoice(
            readAndSend: true, accounts: [AgentApprovalsTests.ava.rawValue, AgentApprovalsTests.bea.rawValue], includeEncrypted: false, notAsked: [],
            understood: true)
        _ = await world.approvals.allow(AgentApprovalsTests.code, choice, accounts: [AgentApprovalsTests.ava, AgentApprovalsTests.bea])
        let client = AgentAppsReader.hex(AgentApprovalsTests.claude.key)
        let reader = AgentAppsReader(agentStore: world.store, paths: world.paths, anchor: world.anchor, sealing: world.sealing)

        // Act
        let off = await world.approvals.setAsk(of: client, kind: .renaming, to: false)
        let afterOff = try await world.grants().map(\.body.options)
        let shown = await reader.apps(for: [AgentApprovalsTests.ava, AgentApprovalsTests.bea])
        let on = await world.approvals.setAsk(of: client, kind: .renaming, to: true)
        let afterOn = try await world.grants().map(\.body.options.asks)

        // Assert
        #expect(off && on)
        #expect(afterOff.map(\.asks) == [AskChoices(notAsked: [.renaming]), AskChoices(notAsked: [.renaming])])
        #expect(afterOff.allSatisfy { $0.encrypted == .excluded })
        guard case .listed(let rows) = shown else {
            Issue.record("the apps did not list: \(shown)")
            return
        }
        #expect(rows.first?.detail?.notAsked == [.renaming])
        #expect(afterOn == [.everything, .everything])
    }

    /// An open step with the display the agent sealed lists its sentence (the app's name filled in), its labelled rows
    /// and preview, and when it lapses; a step with no display lists the line saying Fabric cannot show it. Each ask is
    /// named by the terms of the row drawn, and Allow is recorded as that row's answer under the account's MAC; an
    /// answer naming the step id alone, without the terms that were shown, is refused (P-1). An Allow on an ask the app
    /// withdrew a moment before (the card can still show it) records nothing and says it was withdrawn.
    @Test func askCardListsEachOpenStepAndRecordsTheAnswer() async throws {
        // Arrange
        let world = try await ApprovalWorld.make(publishing: AgentAnswerRulesTests.sending)
        let room = try RoomId("!plans:example.org")
        let shown = try Self.row(1)
        let blank = try Self.row(2)
        let step = try FabricStep(
            kind: try StepKindName("rename_conversation"), template: try StepTemplate("{client} wants to rename a conversation."), slots: [.client],
            rows: [StepRow(label: .conversation, value: .room(room))], preparedCommand: .shown, confirm: .allow, confirmStyle: .standard)
        let display = StepDisplay(
            clientName: "Claude Code", step: step, preview: [StepDisplayRow(label: "New value", value: .text("Q4 plans"))], stepLine: nil)
        let keys = AccessKeyring(account: AgentApprovalsTests.ava, source: world.sealing)
        let sealed = try keys.seal(display.jsonValue().encoded(), column: .stepDisplay, rowKey: Array(shown.id.hex.utf8))
        _ = try await world.store.insertAccessStep(shown, display: sealed)
        _ = try await world.store.insertAccessStep(blank, display: nil)
        let withdrawn = try Self.row(3, state: .withdrawn)
        _ = try await world.store.insertAccessStep(withdrawn, display: nil)

        // Act
        let steps = await world.approvals.pendingSteps(accounts: world.accounts)
        let kept = await world.approvals.answerStep(try #require(steps.first).id, account: AgentApprovalsTests.ava, allow: true)
        let unnamed = await world.approvals.answerStep(shown.id.hex, account: AgentApprovalsTests.ava, allow: true)
        let withdrawnAnswer = await world.approvals.answerStep(StepAnswerTerms(row: withdrawn).text, account: AgentApprovalsTests.ava, allow: true)
        let withdrawnAnswers = try await AgentAccessRegistry.open(world.paths, profile: .app).stepAnswers(withdrawn.id)
        let answers = try await AgentAccessRegistry.open(world.paths, profile: .app).stepAnswers(shown.id)

        // Assert
        #expect(steps.map(\.id) == [StepAnswerTerms(row: shown).text, StepAnswerTerms(row: blank).text])
        #expect(steps.first?.sentence == "Claude Code wants to rename a conversation.")
        #expect(steps.first?.rows == [AgentStepLine(label: "Conversation", value: room.rawValue), AgentStepLine(label: "New value", value: "Q4 plans")])
        #expect(steps.first?.lapses == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(steps.last?.sentence == nil)
        #expect(kept == .kept)
        #expect(unnamed == .failed)
        #expect(withdrawnAnswer == .ended(.withdrawn))
        #expect(withdrawnAnswers.isEmpty)
        #expect(answers.map(\.action) == [.stepAnswer(shown.id, .allowed)])
    }

    /// An open step on ava's account, numbered `number`.
    static func row(_ number: UInt8, state: StepState = .pending) throws -> AccessStepRow {
        AccessStepRow(
            id: try StepID(bytes: Array(repeating: number, count: 16)), client: AgentApprovalsTests.claude.key, account: AgentApprovalsTests.ava,
            kind: try StepKindName("rename_conversation"), tool: try CommandTag("rename_conversation"),
            arguments: try ArgumentDigest(bytes: Array(repeating: number, count: 32)), command: try CommandID(bytes: Array(repeating: number + 10, count: 16)),
            state: state, body: SealedStepBody(bytes: [number]), expiresAt: ServerInstant(milliseconds: 1_800_000_000_000))
    }
}
