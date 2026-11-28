import FabricAccount
import FabricAPI
import FabricCore
import FabricE2EE
import FabricPresentation
import Foundation
import FabricTestTime
import Testing

@testable import FabricUI

/// `SecurityActionModel`: every security action, driven through the pane's model, ends in a typed terminal state
/// whatever the operation reports (EI E7, attack 15, `everySecurityActionReachesTypedTerminalUnderInjectedFailures`,
/// UI part). The operations themselves are scripted: this checks what the pane does with each way they can end;
/// the operations' own behaviour against the server is the integration test of the same name.
@MainActor
struct SecurityActionModelTests {
    /// The account the actions belong to.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A user of the scenarios.
    nonisolated private static let user = try! UserId("@bob:example.org")

    /// Every action the pane can start, with each variant of its input.
    nonisolated private static let actions: [SecurityAction] = [
        .setUpRecovery(.randomKey), .setUpRecovery(.passphrase(Passphrase("a passphrase"))), .changeRecoveryKey(.randomKey),
        .changeRecoveryKey(.passphrase(Passphrase("another"))), .enterRecovery(.recoveryKey(RecoveryKeyText("EsTc 1234"))),
        .enterRecovery(.passphrase(Passphrase("a passphrase"))), .bootstrapCrossSigning, .resetIdentity, .enableBackup,
        .resetBackup(.recoveryKey(RecoveryKeyText("EsTc 1234"))), .resetBackup(nil),
        .exportKeys(destination: URL(filePath: "/keys.txt"), passphrase: Passphrase("file")),
        .importKeys(source: URL(filePath: "/keys.txt"), passphrase: Passphrase("file")), .startVerification(.ownDevices),
        .startVerification(.user(user)), .withdrawVerification(user), .acknowledgeIdentityChange,
    ]

    /// The destructive actions: exactly those that lose something.
    nonisolated private static let destructive: [SecurityAction] = [
        .resetIdentity, .resetBackup(.recoveryKey(RecoveryKeyText("EsTc 1234"))), .resetBackup(nil), .withdrawVerification(user),
    ]

    /// Every way an operation can end, injected one by one.
    nonisolated private static let injected: [SecurityResult] =
        [
            .completed(.done), .completed(.recoveryKeyCreated(RecoveryKeyText("EsTc aaaa"))), .completed(.recoveryKeyCreated(nil)),
            .completed(.recoveryUnlocked), .completed(.exported(sessions: 3)), .completed(.imported(KeyImportCounts())),
            .completed(.verificationStarted(try! FlowID("flow-1"))), .completed(.verificationWithdrawn),
        ] + IdentityOperationEnd.allCases.map { SecurityResult.identityOperationEnded($0) } + [
            .cancelledByUser, .refused(.recoveryNotLoaded), .refused(.recoveryKeyMalformed), .refused(.recoveryInputWrong),
            .refused(.recoverySecretsUseOtherKey), .refused(.noVerifierAvailable), .refused(.peerUnknown), .refused(.keyFileRejected), .refused(.keyPassphraseWrong),
            .refused(.noIdentity), .failed(.connection(.offline)), .failed(.connection(.rateLimited(retryAfter: .seconds(5)))),
            .failed(.connection(.serverUnavailable)), .failed(.storage(.full)), .failed(.storage(.fatal)), .failed(.file), .failed(.internalFault),
            .timedOut,
        ]

    /// An import's counts with twelve keys imported.
    nonisolated private static let twelveImported: KeyImportCounts = {
        var counts = KeyImportCounts()
        counts.imported = 12
        return counts
    }()

    /// A model over `gateway` with a clock the test controls.
    private static func model(_ gateway: ScriptedSecurityGateway, time: ManualTimeSource = ManualTimeSource()) -> SecurityActionModel {
        SecurityActionModel(account: account, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: time.timeSource)
    }

    /// Starts `action` the way the pane does: begin, and confirm when the pane asks.
    private static func start(_ action: SecurityAction, on model: SecurityActionModel) {
        model.begin(action)
        model.confirm()
    }

    /// The state once the model's action has ended.
    private static func settle(_ model: SecurityActionModel) async -> SecurityActionState {
        await model.settled()
        return model.state
    }

    /// Whatever an operation reports, the action ends in `finished` with that typed result.
    @Test func everyActionEndsInATypedResultWhateverTheOperationReports() async {
        // Arrange
        var expected: [SecurityActionState] = []
        var ended: [SecurityActionState] = []

        // Act
        for action in Self.actions {
            for result in Self.injected {
                let model = Self.model(ScriptedSecurityGateway(returning: result))
                Self.start(action, on: model)
                ended.append(await Self.settle(model))
                expected.append(.finished(action, result == .identityOperationEnded(.succeeded) ? .completed(.done) : result))
            }
        }

        // Assert
        #expect(ended == expected)
        #expect(ended.count == Self.actions.count * Self.injected.count)
    }

    /// An operation that never answers ends in `timedOut` at the action's deadline, and its late answer changes nothing,
    /// except an import's: the import goes on in the account's runtime, so its late answer is how it ended (second audit
    /// F8).
    @Test func silentOperationEndsTimedOutAtTheDeadlineAndItsLateAnswerIsDiscarded() async {
        // Arrange
        var stillRunning: [Bool] = []
        var ended: [SecurityActionState] = []
        var afterLateAnswer: [SecurityActionState] = []
        var discarded: [Int] = []
        var sleepersLeft: [Int] = []

        // Act
        for action in Self.actions {
            let release = Gate()
            let time = ManualTimeSource()
            let model = Self.model(
                ScriptedSecurityGateway { _, _ in
                    await release.wait()
                    return .completed(.done)
                }, time: time)
            Self.start(action, on: model)
            await model.awaitHeld(at: release)
            await time.settle()
            await time.advance(by: action.deadline - .seconds(1))
            stillRunning.append(model.state == .running(action) && time.sleeperCount == 1)
            await time.advance(by: .seconds(1))
            ended.append(model.state)
            release.open()
            afterLateAnswer.append(await Self.settle(model))
            discarded.append(model.discardedResults)
            sleepersLeft.append(time.sleeperCount)
        }

        // Assert
        #expect(stillRunning.allSatisfy { $0 })
        #expect(ended == Self.actions.map { .finished($0, .timedOut) })
        #expect(afterLateAnswer == Self.actions.map { $0.showsLateResult ? .finished($0, .completed(.done)) : .finished($0, .timedOut) })
        #expect(discarded == Self.actions.map { $0.showsLateResult ? 0 : 1 })
        #expect(Self.actions.filter(\.showsLateResult).count == 1)
        #expect(sleepersLeft == Self.actions.map { _ in 0 })
    }

    /// An import past its deadline ends with its late result also when the person dismissed the timed-out line, but never
    /// over another action they began meanwhile (second audit F8).
    @Test func aLateImportResultShowsUnlessAnotherActionBegan() async {
        // Arrange
        let importing = SecurityAction.importKeys(source: URL(filePath: "/keys.txt"), passphrase: Passphrase("file"))
        let counts = Self.twelveImported
        var ends: [SecurityActionState] = []

        // Act
        for beganAnother in [false, true] {
            let release = Gate()
            let time = ManualTimeSource()
            let model = Self.model(
                ScriptedSecurityGateway { action, _ in
                    guard case .importKeys = action else {
                        return .completed(.done)
                    }
                    await release.wait()
                    return .completed(.imported(counts))
                }, time: time)
            Self.start(importing, on: model)
            await model.awaitHeld(at: release)
            await time.settle()
            await time.advance(by: importing.deadline)
            model.dismiss()
            if beganAnother {
                model.begin(.resetIdentity)
            }
            release.open()
            ends.append(await Self.settle(model))
        }

        // Assert
        #expect(ends == [.finished(importing, .completed(.imported(counts))), .confirming(.resetIdentity)])
    }

    /// An authentication prompt pauses the deadline: the user may take as long as they need, and cancelling ends the action.
    @Test func authenticationPromptPausesTheDeadlineAndCancellingEndsTheAction() async {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let time = ManualTimeSource()
        let gateway = ScriptedSecurityGateway { _, responder in
            if case .cancel = await responder.respond(to: stage) {
                return .cancelledByUser
            }
            return .completed(.done)
        }
        let model = Self.model(gateway, time: time)
        Self.start(.resetIdentity, on: model)
        await model.awaitAsking(model.stages)
        await time.settle()
        let asked = model.stages.state

        // Act
        await time.advance(by: .seconds(3600))
        let whilePrompted = model.state
        model.stages.cancel()
        let ended = await Self.settle(model)

        // Assert
        #expect(asked == .asking(stage))
        #expect(whilePrompted == .running(.resetIdentity))
        #expect(ended == .finished(.resetIdentity, .cancelledByUser))
    }

    /// After the user answers the prompt, the deadline counts again.
    @Test func deadlineCountsAgainAfterThePromptIsAnswered() async {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let time = ManualTimeSource()
        let never = Gate()
        let gateway = ScriptedSecurityGateway { _, responder in
            _ = await responder.respond(to: stage)
            await never.wait()
            return .completed(.done)
        }
        let model = Self.model(gateway, time: time)
        Self.start(.resetIdentity, on: model)
        await model.awaitAsking(model.stages)
        model.stages.submitPassword("secret")
        await model.awaitHeld(at: never)
        await time.settle()

        // Act
        await time.advance(by: SecurityAction.resetIdentity.deadline - .seconds(1))
        let beforeDeadline = model.state
        await time.advance(by: .seconds(1))
        let ended = model.state
        never.open()
        await model.settled()

        // Assert
        #expect(beforeDeadline == .running(.resetIdentity))
        #expect(ended == .finished(.resetIdentity, .timedOut))
        #expect(model.discardedResults == 1)
        #expect(time.sleeperCount == 0)
    }

    /// Actions that lose something ask first, name what is lost, and declining changes nothing.
    @Test func destructiveActionsAskFirstAndDecliningChangesNothing() {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))
        var asked: [SecurityActionState] = []
        var declined: [SecurityActionState] = []

        // Act
        for action in Self.destructive {
            let model = Self.model(gateway)
            model.begin(action)
            asked.append(model.state)
            model.decline()
            declined.append(model.state)
        }

        // Assert
        #expect(asked == Self.destructive.map { .confirming($0) })
        #expect(declined == Array(repeating: .idle, count: Self.destructive.count))
        #expect(gateway.calls.isEmpty)
        #expect(
            Self.destructive.map(\.consequences) == [
                [.otherDevicesMustVerifyAgain, .recoveryKeyReplaced, .contactsSeeNewIdentity], [.oldBackupUnusable],
                [.oldBackupUnusable, .newBackupOnlyOnThisMac], [.userBecomesUnverified(Self.user)],
            ])
    }

    /// Only the lossy actions ask; every other action starts at once, and every action has a deadline.
    @Test func onlyLossyActionsAskAndEveryActionHasADeadline() {
        // Arrange
        let model = Self.model(ScriptedSecurityGateway { _, _ in .timedOut })

        // Act
        let asking = Self.actions.filter { $0.needsConfirmation }
        model.begin(.enableBackup)

        // Assert
        #expect(Set(asking.map { "\($0)" }) == Set(Self.destructive.map { "\($0)" }))
        #expect(Self.actions.allSatisfy { $0.deadline > .zero })
        #expect(model.state == .running(.enableBackup))
    }

    /// Resetting the backup constructs the consent at the confirmation and no other action carries one.
    @Test func backupResetCarriesTheConsentAndNoOtherActionDoes() async {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))

        // Act
        for action in [SecurityAction.resetBackup(nil), .resetBackupLosingKeys(nil, keysAtRisk: 4), .resetIdentity, .enableBackup] {
            let model = Self.model(gateway)
            Self.start(action, on: model)
            _ = await Self.settle(model)
        }

        // Assert
        #expect(
            gateway.calls == [
                SecurityCall(action: .resetBackup(nil), consent: DestructiveConsent(confirming: .keyBackup(Self.account))),
                SecurityCall(action: .resetBackupLosingKeys(nil, keysAtRisk: 4), consent: DestructiveConsent(confirming: .keyBackup(Self.account))),
                SecurityCall(action: .resetIdentity, consent: nil),
                SecurityCall(action: .enableBackup, consent: nil),
            ])
    }

    /// A second action is ignored while one runs, and dismissing a result returns to idle.
    @Test func secondActionIsIgnoredWhileOneRunsAndDismissReturnsToIdle() async {
        // Arrange
        let release = Gate()
        let gateway = ScriptedSecurityGateway { _, _ in
            await release.wait()
            return .completed(.done)
        }
        let model = Self.model(gateway)
        model.begin(.enableBackup)
        await model.awaitHeld(at: release)

        // Act
        model.begin(.bootstrapCrossSigning)
        let whileRunning = model.state
        release.open()
        let finished = await Self.settle(model)
        model.dismiss()

        // Assert
        #expect(whileRunning == .running(.enableBackup))
        #expect(finished == .finished(.enableBackup, .completed(.done)))
        #expect(model.state == .idle)
        #expect(gateway.calls.map(\.action) == [.enableBackup])
    }
}
