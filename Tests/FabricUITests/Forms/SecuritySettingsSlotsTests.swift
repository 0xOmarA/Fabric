import FabricAccount
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// What Settings' security rows do (DESIGN.md 3.14.12, 3.14.13, 3.24.6): the Key backup checkbox asks before turning
/// backup off, the card's slots follow the account, and the devices list reads This Mac and when each device was seen.
@MainActor
struct SecuritySettingsSlotsTests {
    /// The account the actions belong to.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// `uncheckingKeyBackupAsksThenDisables`: unchecking asks "Turn Off Key Backup?" and sends nothing; Cancel sends
    /// nothing; Turn Off runs `disableBackup` once; checking runs `enableBackup` at once.
    @Test func uncheckingKeyBackupAsksThenDisables() async {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))
        let actions = SecurityActionModel(account: Self.account, gateway: gateway, stages: UIAStageModel(), time: ManualTimeSource().timeSource)
        let toggle = KeyBackupToggle(actions: actions)

        // Act
        toggle.set(false)
        let asked = toggle.state
        let callsWhileAsking = gateway.calls
        toggle.cancelTurnOff()
        let afterCancel = gateway.calls
        toggle.set(false)
        toggle.confirmTurnOff()
        await actions.settled()
        let afterTurnOff = gateway.calls
        toggle.set(true)
        await actions.settled()

        // Assert
        #expect(asked == .askingToTurnOff)
        #expect(callsWhileAsking.isEmpty)
        #expect(afterCancel.isEmpty)
        #expect(afterTurnOff == [SecurityCall(action: .disableBackup, consent: nil)])
        #expect(toggle.state == .idle)
        #expect(gateway.calls == [SecurityCall(action: .disableBackup, consent: nil), SecurityCall(action: .enableBackup, consent: nil)])
    }

    /// The card's slots (3.24.6): a member account fills This Mac, Recovery and Key backup from the overview; without a
    /// full account those three report nothing; before the first read the rows wait.
    @Test func encryptionSlotsFollowTheAccount() {
        // Arrange
        let overview = SecurityOverview(
            identity: .verified, recovery: .loaded(.configured), keyStorage: .backupUntrusted, flows: [],
            backup: KeyBackupFacts(preference: .enabled, activity: .notBackingUp))

        // Act
        let member = SecuritySettingsView.content(of: overview, fullAccount: true)
        let guest = SecuritySettingsView.content(of: overview, fullAccount: false)
        let loading = SecuritySettingsView.content(of: nil, fullAccount: true)

        // Assert
        #expect(member.thisMac == ThisMacRowContent(.verified))
        #expect(member.recovery == KeyStorageLine(.backupUntrusted))
        #expect(member.keyBackup == KeyBackupRowContent(choice: .enabled, activity: .notBackingUp))
        #expect(guest == SecurityEncryptionContent(thisMac: nil, recovery: nil, keyBackup: nil))
        #expect(loading.thisMac?.isLoading == true)
        #expect(loading.recovery?.isLoading == true)
    }

    /// Each security action spins the row it belongs to, so the right row shows the spinner.
    @Test func runningActionsSpinTheirOwnRow() {
        // Arrange
        let actions: [(SecurityAction, SecuritySlot)] = [
            (.startVerification(.ownDevices), .thisMac), (.resetIdentity, .thisMac), (.resetBackup, .recovery), (.enterRecovery(.recoveryKey(RecoveryKeyText("EsTc"))), .recovery),
            (.enableBackup, .keyBackup), (.disableBackup, .keyBackup), (.exportKeys(destination: URL(filePath: "/k.txt"), passphrase: Passphrase("p")), .messageKeys),
        ]

        // Act
        let slots = actions.map { SecuritySettingsView.slot(of: $0.0) }

        // Assert
        #expect(slots == actions.map(\.1))
    }

    /// The devices list (3.14.13): This Mac reads "This Mac" with the laptop, another device when it was last seen,
    /// an unnamed device its device ID, and the seal follows cross-signing.
    @Test func deviceRowsReadThisMacAndLastSeen() throws {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let locale = Locale(identifier: "en_US")
        let mac = DeviceSession(id: try DeviceId("MAC"), name: UserText("Fabric on Mac Studio"), lastSeen: now, isCurrent: true)
        let phone = DeviceSession(id: try DeviceId("PHONE"), name: UserText("Element on Pixel 8"), lastSeen: now - 2 * 86_400, isCurrent: false)
        let fresh = DeviceSession(id: try DeviceId("FRESH"), name: nil, lastSeen: now - 30, isCurrent: false)
        let unseen = DeviceSession(id: try DeviceId("UNSEEN"), name: UserText("Old desktop"), lastSeen: nil, isCurrent: false)

        // Act
        let rows = [
            DeviceRowContent(mac, verified: true, now: now, locale: locale), DeviceRowContent(phone, verified: false, now: now, locale: locale),
            DeviceRowContent(fresh, verified: false, now: now, locale: locale), DeviceRowContent(unseen, verified: true, now: now, locale: locale),
        ]

        // Assert
        #expect(rows.map(\.detail) == ["This Mac", "Last seen 2 days ago", "Last seen just now", "UNSEEN"])
        #expect(rows.map(\.name) == ["Fabric on Mac Studio", "Element on Pixel 8", "FRESH", "Old desktop"])
        #expect(rows.map(\.glyph) == [.desktop, .phone, .desktop, .desktop])
        #expect(rows.map(\.isVerified) == [true, false, false, true])
    }
}
