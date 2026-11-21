import FabricAccount
import FabricAPI
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestTime
import Testing

@testable import FabricUI

/// The security actions that turn key backup off and repair the key storage (EI 1.26, 1.27, E7; the A50 repair R196 and
/// the A51 repair R062): each ends in a typed terminal state whatever the gateway reports, only removing other copies asks
/// first and hands its consent on, and every repair of the configuration verdict maps to the actions that perform it.
@MainActor
struct SecurityRepairActionTests {
    /// The account the actions belong to.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// A key ID other than the default.
    nonisolated private static let otherKey = try! SecretStorageKeyId("other")

    /// The entry of the default key.
    nonisolated private static let entry = RecoveryEntry.recoveryKey(RecoveryKeyText("EsTc 1234"))

    /// The entry of the other key.
    nonisolated private static let otherEntry = RecoveryEntry.passphrase(Passphrase("the other passphrase"))

    /// Every action this change adds, with each variant of its input.
    nonisolated private static let actions: [SecurityAction] = [
        .disableBackup, .storeHeldSecrets(entry), .storeHeldSecrets(otherEntry),
        .reencryptUnderDefault(defaultKey: entry, otherKey: nil, obtaining: .crossSigningMaster),
        .reencryptUnderDefault(defaultKey: entry, otherKey: otherEntry, obtaining: .megolmBackupV1), .removeOtherCopies(.megolmBackupV1, [otherKey]),
    ]

    /// Ways a gateway can end them, the new completion among them.
    nonisolated private static let injected: [SecurityResult] =
        [.completed(.done), .completed(.backupKeyAccepted), .completed(.recoveryUnlocked)]
        + IdentityOperationEnd.allCases.map { SecurityResult.identityOperationEnded($0) } + [
            .cancelledByUser, .refused(.recoveryNotLoaded), .refused(.recoveryKeyMalformed), .refused(.recoveryInputWrong),
            .refused(.recoverySecretsUseOtherKey), .failed(.connection(.offline)), .failed(.storage(.full)), .failed(.internalFault),
            .failed(.accountRestricted(nil)), .timedOut,
        ]

    /// Whatever the gateway reports, each new action ends in `finished` with that typed result (a successful identity
    /// operation as a completed `done`).
    @Test func newBackupAndRepairActionsReachATypedTerminalUnderEveryInjectedResult() async {
        // Arrange
        var expected: [SecurityActionState] = []
        var ended: [SecurityActionState] = []

        // Act
        for action in Self.actions {
            for result in Self.injected {
                let model = Self.model(ScriptedSecurityGateway(returning: result))
                model.begin(action)
                model.confirm()
                await model.settled()
                ended.append(model.state)
                let expectedResult: SecurityResult = result == .identityOperationEnded(.succeeded) ? .completed(.done) : result
                expected.append(.finished(action, expectedResult))
            }
        }

        // Assert
        #expect(ended == expected)
        #expect(ended.count == Self.actions.count * Self.injected.count)
    }

    /// The two actions that lose something ask first and name it: turning backup off (new message keys are no longer backed
    /// up) and removing the other copies (whoever holds another key loses access); only the removal passes a consent to
    /// the gateway, since turning backup off deletes nothing already backed up. The re-encryption repairs lose nothing
    /// and start at once. Every new action is a recovery-and-backup action with a deadline.
    @Test func turningBackupOffAndRemovingOtherCopiesAskAndOnlyTheRemovalCarriesAConsent() async {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))
        let removal = SecurityAction.removeOtherCopies(.megolmBackupV1, [Self.otherKey])
        let asking: [SecurityAction] = [.disableBackup, removal]
        var asked: [SecurityActionState] = []

        // Act
        for action in Self.actions {
            let model = Self.model(gateway)
            model.begin(action)
            asked.append(model.state)
            model.confirm()
            await model.settled()
        }

        // Assert
        #expect(asked == Self.actions.map { asking.contains($0) ? .confirming($0) : .running($0) })
        #expect(SecurityAction.disableBackup.consequences == [.newKeysNotBackedUp])
        #expect(removal.consequences == [.otherKeysLoseAccess])
        #expect(Self.actions.filter { !asking.contains($0) }.allSatisfy { $0.consequences.isEmpty })
        #expect(
            gateway.calls == Self.actions.map {
                SecurityCall(action: $0, consent: $0 == removal ? DestructiveConsent(confirming: .secretStorageCopies(Self.account)) : nil)
            })
        #expect(Self.actions.allSatisfy { $0.accountAction == .recoveryAndBackup && $0.deadline == .seconds(120) })
    }

    /// Each repair the configuration verdict can name maps to its offer, and each offer, given the user's input, to the
    /// actions the gateway runs for it; the one repair no action performs yet (resuming an operation) says so instead of
    /// mapping to nothing.
    @Test func everyKeyStorageRepairMapsToTheActionsThatPerformIt() throws {
        // Arrange
        let operation = IntentID.random()
        let repairs: [ConfigurationRepair] = [
            .wait, .none, .setupRecovery, .reencryptUnderDefault(obtaining: .crossSigningMaster, from: Self.otherKey), .storeHeldSecrets,
            .adoptBackupKeyOrResetBackup, .resumeOperation(operation), .dropStaleKeysAndReverify([.master]),
            .removeOtherCopies(.megolmBackupV1, [Self.otherKey]), .enterRecoveryKeyOrResetBackup,
        ]

        // Act
        let offers = repairs.map(SecurityRepairOffer.init)
        let actions = offers.map { $0.actions(recovery: Self.entry, otherKey: Self.otherEntry, choice: .randomKey) }
        let withoutInput = offers.map { $0.actions(recovery: nil, otherKey: nil, choice: nil) }

        // Assert
        #expect(
            offers == [
                .waitForData, .nothing, .setUpRecovery, .reencryptUnderDefault(secret: .crossSigningMaster, key: Self.otherKey), .storeHeldSecrets,
                .enterRecoveryOrResetBackup, .notYetAvailable(.resumeOperation(operation)), .verifyThisDevice,
                .removeOtherCopies(.megolmBackupV1, [Self.otherKey]), .enterRecoveryOrResetBackup,
            ])
        #expect(
            actions == [
                [], [], [.setUpRecovery(.randomKey)], [.reencryptUnderDefault(defaultKey: Self.entry, otherKey: Self.otherEntry, obtaining: .crossSigningMaster)],
                [.storeHeldSecrets(Self.entry)], [.enterRecovery(Self.entry), .resetBackup(Self.entry)], [], [.startVerification(.ownDevices)],
                [.removeOtherCopies(.megolmBackupV1, [Self.otherKey])], [.enterRecovery(Self.entry), .resetBackup(Self.entry)],
            ])
        #expect(
            withoutInput == [
                [], [], [], [], [], [.resetBackup(nil)], [], [.startVerification(.ownDevices)], [.removeOtherCopies(.megolmBackupV1, [Self.otherKey])],
                [.resetBackup(nil)],
            ])
    }

    /// A model over `gateway` with a clock the test controls.
    private static func model(_ gateway: ScriptedSecurityGateway) -> SecurityActionModel {
        SecurityActionModel(account: account, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
    }
}
