import AppKit
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricTestTime
import Testing

@testable import FabricUI

/// What the Settings panes draw from their facts (DESIGN.md 3.24): the encryption card's rows from the security overview
/// and its status strip from the running action, the keyword field's edits, the camera pop-up, the email and phone
/// card's states, the Devices card's arrow keys and the Agents pane's set-ups.
@MainActor
struct SettingsPaneRowsTests {
    /// An overview of `identity` and `recovery` whose key storage reads `keyStorage`.
    static func overview(
        _ identity: OwnIdentityState, recovery: SecretStorageState = .loaded(.configured), keyStorage: CryptoConfigurationVerdict = .consistent
    ) -> SecurityOverview {
        SecurityOverview(identity: identity, recovery: recovery, keyStorage: keyStorage, flows: [])
    }

    /// An unverified Mac is offered Verify This Mac… only while another device can verify it; with recovery set up and no
    /// other device it is offered the recovery key instead, and with neither only Reset Identity…, so no button starts a
    /// verification nothing can answer.
    @Test func thisMacOffersOnlyWhatCanVerifyIt() throws {
        // Arrange
        let other = try DeviceId("PIXEL8")
        let withVerifier = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [other], recovery: .configured)))
        let recoveryOnly = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)))
        let nothing = Self.overview(.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .notConfigured)), recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage)

        // Act
        let verify = EncryptionRows.thisMac(withVerifier)
        let recover = EncryptionRows.thisMac(recoveryOnly)
        let reset = EncryptionRows.thisMac(nothing)

        // Assert
        #expect(verify.button == .action(PrivacyCopy.verifyMac, .startVerification(.ownDevices)))
        #expect(recover.button == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(recover.line == PrivacyCopy.macUnverifiedUseRecovery)
        #expect(reset.button == nil)
        #expect(reset.link == .action(SecurityCopy.resetIdentity, .resetIdentity))
    }

    /// Key backup reads the key storage verdict: on and trusted shows the checkbox on (a click turns it off), turned off
    /// shows it off (a click turns it on), and a backup this Mac cannot read offers the recovery key and Reset Key Backup….
    @Test func keyBackupRowFollowsTheVerdict() {
        // Arrange
        let on = Self.overview(.verified, keyStorage: .consistent)
        let off = Self.overview(.verified, keyStorage: .backupDisabledByPreference)
        let untrusted = Self.overview(.verified, keyStorage: .backupUntrusted)

        // Act
        let onRow = EncryptionRows.backup(on)
        let offRow = EncryptionRows.backup(off)
        let untrustedRow = EncryptionRows.backup(untrusted)

        // Assert
        #expect(onRow.toggle?.isOn == true)
        #expect(onRow.toggle?.action == .disableBackup)
        #expect(onRow.line == PrivacyCopy.backupOn)
        #expect(offRow.toggle?.action == .enableBackup)
        #expect(untrustedRow.toggle == nil)
        #expect(untrustedRow.button == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(untrustedRow.link == .action(SecurityCopy.resetBackup, .resetBackup))
    }

    /// Recovery that is set up offers Change Recovery Key… and Enter Recovery Key…, and a key storage that misses secrets
    /// offers the repair's recovery key; every control is gated by the account action its work is.
    @Test func recoveryRowOffersTheRecoveryKeyAndTheRepair() {
        // Arrange
        let configured = Self.overview(.verified)
        let missing = Self.overview(.verified, keyStorage: .crossSigningMissingFromSecretStorage)

        // Act
        let row = EncryptionRows.recovery(configured)
        let repair = EncryptionRows.recovery(missing)

        // Assert
        #expect(row.button == .sheet(SecurityCopy.changeRecoveryKey, .changeRecoveryKey))
        #expect(row.link == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(repair.button == .sheet(SecurityCopy.enterRecovery, .repair(.storeHeldSecrets)))
        #expect(row.link?.accountAction == .recoveryAndBackup)
        #expect(EncryptionRows.messageKeys.map(\.accountAction) == [.exportKeys, .importKeys])
    }

    /// The status strip says how an action ended, also when it was refused or failed, and waits for confirmation with
    /// what a destructive action loses; the card's controls wait while it does.
    @Test func statusStripSaysEveryEnd() {
        // Arrange
        let refused = SecurityActionState.finished(.enableBackup, .refused(.recoveryNotLoaded))
        let failed = SecurityActionState.finished(.resetBackup, .failed(.internalFault))
        let confirming = SecurityActionState.confirming(.resetBackup)

        // Act
        let refusedStrip = EncryptionStatus(refused)
        let failedStrip = EncryptionStatus(failed)
        let confirmingStrip = EncryptionStatus(confirming)

        // Assert
        #expect(refusedStrip == .finished(sentence: SecurityCopy.result(.refused(.recoveryNotLoaded)), succeeded: false, recoveryKey: nil))
        #expect(failedStrip == .finished(sentence: SecurityCopy.result(.failed(.internalFault)), succeeded: false, recoveryKey: nil))
        #expect(confirmingStrip == .confirming(title: SecurityCopy.confirmationTitle(.resetBackup), consequences: [SecurityCopy.consequence(.oldBackupUnusable)]))
        #expect(confirmingStrip.isBusy)
        #expect(EncryptionStatus(.idle) == .none)
    }

    /// Pasting two keywords adds both, deleting two tokens removes both, and a keyword that arrived from another device
    /// while the person types is never removed by a keystroke.
    @Test func keywordFieldKeepsEveryEdit() {
        // Arrange
        let coordinator = KeywordTokenField.Coordinator(keywords: ["fabric"], change: { _ in })

        // Act
        let pasted = coordinator.added(["deploy", " outage", "fabric"])
        coordinator.follow(["fabric", "deploy", "outage", "synced"], editing: true)
        let deleted = coordinator.removed(now: ["fabric"])

        // Assert
        #expect(pasted == [.addKeyword("deploy"), .addKeyword("outage")])
        #expect(deleted == [.removeKeyword("deploy"), .removeKeyword("outage")])
        #expect(coordinator.known == ["fabric", "synced"])
    }

    /// Keyword edits made while a change is in flight wait for it and then go out in order, none dropped.
    @Test func keywordEditsWaitForTheChangeInFlight() async {
        // Arrange
        let release = Gate()
        let controller = ScriptedNotificationController {
            await release.wait()
            return .applied
        }
        let model = NotificationSettingsModel(
            snapshot: NotificationSettingsSnapshot(
                effective: .on, deviceDelivery: .on, privacy: .full, receipts: .publicReceipt, background: .on, agent: .running, groupRooms: .everyMessage,
                directChats: .on, calls: .on, invites: .on, keywords: ["fabric"], everythingOff: false),
            controller: controller, time: ManualTimeSource().timeSource)

        // Act
        model.applyKeywords([.addKeyword("deploy"), .addKeyword("outage")])
        await model.awaitHeld(at: release)
        model.applyKeywords([.removeKeyword("fabric")])
        release.open()
        await model.settled()

        // Assert
        #expect(controller.changes == [.rule(.addKeyword("deploy")), .rule(.addKeyword("outage")), .rule(.removeKeyword("fabric"))])
        #expect(model.waitingKeywordEdits == 0)
    }

    /// The camera pop-up keys the choice by the camera's identifier: a list that changed order still shows the pinned
    /// camera, and a pinned camera that is not connected shows System Default.
    @Test func cameraChoiceFollowsTheDeviceNotItsPlace() {
        // Arrange
        let studio = CameraDescription(uniqueID: "CAM-STUDIO", name: "Studio Display Camera")
        let builtIn = CameraDescription(uniqueID: "CAM-BUILTIN", name: "FaceTime HD Camera")

        // Act
        let before = CameraRow.index(of: "CAM-STUDIO", in: [studio, builtIn])
        let reordered = CameraRow.index(of: "CAM-STUDIO", in: [builtIn, studio])
        let unplugged = CameraRow.index(of: "CAM-STUDIO", in: [builtIn])

        // Assert
        #expect(before == 1)
        #expect(reordered == 2)
        #expect(unplugged == 0)
        #expect(CameraRow.camera(at: 2, in: [builtIn, studio]) == "CAM-STUDIO")
        #expect(CameraRow.camera(at: 0, in: [builtIn, studio]) == nil)
    }

    /// The email and phone card says "No Email or Phone" only for an answer that lists none: while it is read and after a
    /// failed read it says so instead.
    @Test func emailAndPhoneCardTellsItsStates() {
        // Arrange
        let cards = [ContactsCard.loading, .failed, .listed([])]

        // Act
        let lines = cards.map(\.line)

        // Assert
        #expect(lines == [AccountFormCopy.contactsLoading, AccountFormCopy.contactsFailed, AccountFormCopy.noEmailOrPhone])
        #expect(ContactsCard.failed.addresses.isEmpty)
        #expect(ContactsCard.listed(["ava@example.org"]).addresses == ["ava@example.org"])
    }

    /// ↑ and ↓ choose the device above and below in the Devices card, within the list; with none chosen the first.
    @Test func devicesArrowKeysChooseTheNextDevice() throws {
        // Arrange
        let devices = try ["APPROLEDEV", "OLDLAPTOP", "PIXEL8"].map { try DeviceId($0) }

        // Act
        let down = DeviceChoice.moved(from: devices[0], in: devices, by: 1)
        let pastEnd = DeviceChoice.moved(from: devices[2], in: devices, by: 1)
        let up = DeviceChoice.moved(from: devices[1], in: devices, by: -1)
        let none = DeviceChoice.moved(from: nil, in: devices, by: 1)

        // Assert
        #expect(down == devices[1])
        #expect(pastEnd == devices[2])
        #expect(up == devices[0])
        #expect(none == devices[0])
    }

    /// Copy Setup writes agent access 3.9's set-up for each target with the helper's path, and the Agents row counts the
    /// requests waiting.
    @Test func agentSetupsNameTheHelper() {
        // Arrange
        let helper = "/Applications/Fabric.app/Contents/Helpers/fabric-mcp"
        let facts = AgentsFacts(
            access: .known(true),
            apps: .listed([
                AgentAppRow(id: "K7Q-42F", name: "Claude Code", status: AgentsCopy.waiting, request: "K7Q-42F"),
                AgentAppRow(id: "ab", name: "Claude Desktop", status: AgentsCopy.canRead),
            ]), helperPath: helper)

        // Act
        let setups = (0..<AgentsCopy.targets.count).map { AgentsCopy.setup(target: $0, helperPath: helper) }

        // Assert
        #expect(setups[0] == "claude mcp add --scope user fabric -- \"\(helper)\"")
        #expect(setups[1] == "claude mcp add --scope user fabric-live -- \"\(helper)\" --claude-channel")
        #expect(setups[2] == "{\"mcpServers\": {\"fabric\": {\"command\": \"\(helper)\"}}}")
        #expect(setups[3] == helper)
        #expect(facts.pendingRequests == 1)
        #expect(AgentsFacts(access: .known(false), apps: .reading, helperPath: helper).enabled == false)
    }
}
