import FabricAccount
import FabricAPI
import FabricCore
import FabricE2EE
import Foundation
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
        .enterRecovery(.passphrase(Passphrase("a passphrase"))), .bootstrapCrossSigning, .resetIdentity, .enableBackup, .resetBackup,
        .exportKeys(destination: URL(filePath: "/keys.txt"), passphrase: Passphrase("file")),
        .importKeys(source: URL(filePath: "/keys.txt"), passphrase: Passphrase("file")), .startVerification(.ownDevices),
        .startVerification(.user(user)), .withdrawVerification(user), .acknowledgeIdentityChange,
    ]

    /// The destructive actions: exactly those that lose something.
    nonisolated private static let destructive: [SecurityAction] = [.resetIdentity, .resetBackup, .withdrawVerification(user)]

    /// Every way an operation can end, injected one by one.
    nonisolated private static let injected: [SecurityResult] =
        [
            .completed(.done), .completed(.recoveryKeyCreated(RecoveryKeyText("EsTc aaaa"))), .completed(.recoveryKeyCreated(nil)),
            .completed(.recoveryUnlocked), .completed(.exported(sessions: 3)), .completed(.imported(sessions: 0)),
            .completed(.verificationStarted(try! FlowID("flow-1"))), .completed(.verificationWithdrawn),
        ] + IdentityOperationEnd.allCases.map { SecurityResult.identityOperationEnded($0) } + [
            .cancelledByUser, .refused(.recoveryNotLoaded), .refused(.recoveryKeyMalformed), .refused(.recoveryInputWrong),
            .refused(.recoverySecretsUseOtherKey), .refused(.noVerifierAvailable), .refused(.peerUnknown), .refused(.keyFileRejected),
            .refused(.noIdentity), .failed(.connection(.offline)), .failed(.connection(.rateLimited(retryAfter: .seconds(5)))),
            .failed(.connection(.serverUnavailable)), .failed(.storage(.full)), .failed(.storage(.fatal)), .failed(.file), .failed(.internalFault),
            .timedOut,
        ]

    /// A model over `gateway` with a clock the test controls.
    private static func model(_ gateway: ScriptedSecurityGateway, clock: ManualTestClock = ManualTestClock()) -> SecurityActionModel {
        SecurityActionModel(account: account, gateway: gateway, stages: UIAStageModel(), clock: clock)
    }

    /// Starts `action` the way the pane does: begin, and confirm when the pane asks.
    private static func start(_ action: SecurityAction, on model: SecurityActionModel) {
        model.begin(action)
        model.confirm()
    }

    /// Waits for the model to leave `running`.
    private static func settle(_ model: SecurityActionModel) async -> SecurityActionState {
        await awaitState(of: model) { if case .finished = $0 { true } else { false } }
    }

    /// Whatever an operation reports, the action ends in `finished` with that typed result.
    @Test(.timeLimit(.minutes(2))) func everyActionEndsInATypedResultWhateverTheOperationReports() async {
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

    /// An operation that never answers ends in `timedOut` at the action's deadline, and its late answer changes nothing.
    @Test(.timeLimit(.minutes(2))) func silentOperationEndsTimedOutAtTheDeadlineAndItsLateAnswerIsDiscarded() async {
        // Arrange
        var stillRunning: [Bool] = []
        var ended: [SecurityActionState] = []
        var afterLateAnswer: [SecurityActionState] = []

        // Act
        for action in Self.actions {
            let release = Gate()
            let clock = ManualTestClock()
            let model = Self.model(
                ScriptedSecurityGateway { _, _ in
                    await release.wait()
                    return .completed(.done)
                }, clock: clock)
            Self.start(action, on: model)
            while clock.sleeperCount == 0 {
                await Task.yield()
            }
            clock.advance(by: action.deadline - .seconds(1))
            stillRunning.append(model.state == .running(action))
            clock.advance(by: .seconds(1))
            ended.append(await Self.settle(model))
            await release.open()
            while model.discardedResults < 1 {
                await Task.yield()
            }
            afterLateAnswer.append(model.state)
        }

        // Assert
        #expect(stillRunning.allSatisfy { $0 })
        #expect(ended == Self.actions.map { .finished($0, .timedOut) })
        #expect(afterLateAnswer == ended)
    }

    /// An authentication prompt pauses the deadline: the user may take as long as they need, and cancelling ends the action.
    @Test(.timeLimit(.minutes(1))) func authenticationPromptPausesTheDeadlineAndCancellingEndsTheAction() async {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let clock = ManualTestClock()
        let gateway = ScriptedSecurityGateway { _, responder in
            if case .cancel = await responder.respond(to: stage) {
                return .cancelledByUser
            }
            return .completed(.done)
        }
        let model = Self.model(gateway, clock: clock)
        Self.start(.resetIdentity, on: model)
        _ = await awaitState(of: model.stages) { $0 == .asking(stage) }

        // Act
        clock.advance(by: .seconds(3600))
        let whilePrompted = model.state
        model.stages.cancel()
        let ended = await Self.settle(model)

        // Assert
        #expect(whilePrompted == .running(.resetIdentity))
        #expect(ended == .finished(.resetIdentity, .cancelledByUser))
    }

    /// After the user answers the prompt, the deadline counts again.
    @Test(.timeLimit(.minutes(1))) func deadlineCountsAgainAfterThePromptIsAnswered() async {
        // Arrange
        let stage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)
        let clock = ManualTestClock()
        let never = Gate()
        let gateway = ScriptedSecurityGateway { _, responder in
            _ = await responder.respond(to: stage)
            await never.wait()
            return .completed(.done)
        }
        let model = Self.model(gateway, clock: clock)
        Self.start(.resetIdentity, on: model)
        _ = await awaitState(of: model.stages) { $0 == .asking(stage) }
        model.stages.submitPassword("secret")
        while clock.sleeperCount == 0 {
            await Task.yield()
        }

        // Act
        clock.advance(by: SecurityAction.resetIdentity.deadline)
        let ended = await Self.settle(model)
        await never.open()

        // Assert
        #expect(ended == .finished(.resetIdentity, .timedOut))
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
        #expect(declined == [.idle, .idle, .idle])
        #expect(gateway.calls.isEmpty)
        #expect(
            Self.destructive.map(\.consequences) == [
                [.otherDevicesMustVerifyAgain, .recoveryKeyReplaced, .contactsSeeNewIdentity], [.oldBackupUnusable],
                [.userBecomesUnverified(Self.user)],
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
    @Test(.timeLimit(.minutes(1))) func backupResetCarriesTheConsentAndNoOtherActionDoes() async {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))

        // Act
        for action in [SecurityAction.resetBackup, .resetIdentity, .enableBackup] {
            let model = Self.model(gateway)
            Self.start(action, on: model)
            _ = await Self.settle(model)
        }

        // Assert
        #expect(
            gateway.calls == [
                SecurityCall(action: .resetBackup, consent: DestructiveConsent(confirming: .keyBackup(Self.account))),
                SecurityCall(action: .resetIdentity, consent: nil),
                SecurityCall(action: .enableBackup, consent: nil),
            ])
    }

    /// A second action is ignored while one runs, and dismissing a result returns to idle.
    @Test(.timeLimit(.minutes(1))) func secondActionIsIgnoredWhileOneRunsAndDismissReturnsToIdle() async {
        // Arrange
        let release = Gate()
        let gateway = ScriptedSecurityGateway { _, _ in
            await release.wait()
            return .completed(.done)
        }
        let model = Self.model(gateway)
        model.begin(.enableBackup)

        // Act
        model.begin(.bootstrapCrossSigning)
        let whileRunning = model.state
        await release.open()
        let finished = await Self.settle(model)
        model.dismiss()

        // Assert
        #expect(whileRunning == .running(.enableBackup))
        #expect(finished == .finished(.enableBackup, .completed(.done)))
        #expect(model.state == .idle)
        #expect(gateway.calls.map(\.action) == [.enableBackup])
    }
}
