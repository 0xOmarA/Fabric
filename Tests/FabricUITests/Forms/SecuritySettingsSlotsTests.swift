import FabricAccount
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestTime
import Foundation
import SwiftUI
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
    /// full account those three report nothing; before the first read the rows wait. Enter Recovery Key… shows once: on
    /// the This Mac row of an unverified Mac that offers it, otherwise as the Recovery row's link; Change Recovery Key…
    /// shows only beside a verified Mac, the only kind that holds the keys it writes with. An unverified Mac with
    /// a backup on the server (whose verdict is `backupUntrusted`, nothing on it trusting the identity yet) offers the
    /// recovery key once, on the This Mac row, and no Reset Key Backup…. The Key backup row reads who turned backup off.
    @Test func encryptionSlotsFollowTheAccount() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let overview = SecurityOverview(
            identity: .verified, recovery: .loaded(.configured), keyStorage: .backupUntrusted, flows: [],
            backup: KeyBackupFacts(choice: .enabled, activity: .notBackingUp))
        let unverified = SecurityOverview(
            identity: .thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)), recovery: .loaded(.configured),
            keyStorage: .consistent, flows: [], verifiers: [phone])
        let verified = SecurityOverview(identity: .verified, recovery: .loaded(.configured), keyStorage: .consistent, flows: [])
        let newSignIn = SecurityOverview(
            identity: .thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)), recovery: .loaded(.configured),
            keyStorage: .backupUntrusted, flows: [], backup: KeyBackupFacts(choice: .enabled, activity: .notBackingUp), verifiers: [phone])
        let alone = SecurityOverview(
            identity: .thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)), recovery: .loaded(.configured),
            keyStorage: .backupUntrusted, flows: [])
        let offElsewhere = SecurityOverview(
            identity: .verified, recovery: .loaded(.configured), keyStorage: .backupDisabledByPreference, flows: [],
            backup: KeyBackupFacts(choice: .disabled(.anotherDevice), activity: .notBackingUp))

        // Act
        let member = SecuritySettingsView.content(of: overview, fullAccount: true)
        let guest = SecuritySettingsView.content(of: overview, fullAccount: false)
        let loading = SecuritySettingsView.content(of: nil, fullAccount: true)
        let once = SecuritySettingsView.content(of: unverified, fullAccount: true)
        let onRecovery = SecuritySettingsView.content(of: verified, fullAccount: true)
        let signedIn = SecuritySettingsView.content(of: newSignIn, fullAccount: true)
        let lone = SecuritySettingsView.content(of: alone, fullAccount: true)
        let elsewhere = SecuritySettingsView.content(of: offElsewhere, fullAccount: true)

        // Assert
        #expect(member.thisMac == ThisMacRowContent(.verified))
        #expect(member.recovery == KeyStorageLine(.backupUntrusted))
        #expect(member.keyBackup == KeyBackupRowContent(choice: .enabled, activity: .notBackingUp))
        #expect(guest == SecurityEncryptionContent(thisMac: nil, recovery: nil, keyBackup: nil))
        #expect(loading.thisMac?.isLoading == true)
        #expect(loading.recovery?.isLoading == true)
        #expect(once.thisMac?.links == [.enterRecoveryKey, .resetIdentity])
        #expect(once.recovery?.sentence == SecurityRowCopy.recoverySetUp)
        #expect(once.recovery?.fix == nil, "Change Recovery Key… beside an unverified Mac can only fail")
        #expect(once.recovery?.link == nil)
        #expect(onRecovery.recovery?.fix == .changeRecoveryKey)
        #expect(onRecovery.recovery?.link == .enterRecoveryKey)
        #expect(signedIn.thisMac?.button == .verifyWithAnotherDevice)
        #expect(signedIn.thisMac?.links == [.enterRecoveryKey, .resetIdentity])
        #expect(signedIn.recovery?.sentence == SecurityRowCopy.backupAwaitsThisMac)
        #expect(signedIn.recovery?.fix == nil)
        #expect(signedIn.recovery?.link == nil)
        #expect(lone.thisMac?.button == .enterRecoveryKey)
        #expect(lone.recovery?.fix == nil)
        #expect(lone.recovery?.link == nil)
        #expect(elsewhere.keyBackup?.isChecked == false)
        #expect(elsewhere.keyBackup?.help == SecurityRowCopy.backupOffElsewhere)
    }

    /// Each security action spins the row it belongs to, so the right row shows the spinner.
    @Test func runningActionsSpinTheirOwnRow() {
        // Arrange
        let actions: [(SecurityAction, SecuritySlot)] = [
            (.startVerification(.ownDevices), .thisMac), (.resetIdentity, .thisMac), (.resetBackup(nil), .recovery), (.enterRecovery(.recoveryKey(RecoveryKeyText("EsTc"))), .recovery),
            (.enableBackup, .keyBackup), (.disableBackup, .keyBackup), (.exportKeys(destination: URL(filePath: "/k.txt"), passphrase: Passphrase("p")), .messageKeys),
        ]

        // Act
        let slots = actions.map { SecuritySettingsView.slot(of: $0.0) }

        // Assert
        #expect(slots == actions.map(\.1))
    }

    /// `recoveryFixesRunTheVerdictsRepair`: each key storage fix runs the verdict's own repair with the key the user types:
    /// a missing secret writes the held secrets, a secret under an older key re-encrypts under the default (with the older
    /// key when the user gives it), the backup verdicts adopt the entry, Remove Other Copies… and Verify This Mac… start
    /// without a sheet, and no fix opens the plain recovery entry in place of its repair.
    @Test func recoveryFixesRunTheVerdictsRepair() throws {
        // Arrange
        let older = try SecretStorageKeyId("older")
        let current = RecoveryEntry.passphrase(Passphrase("current words"))
        let previous = RecoveryEntry.passphrase(Passphrase("older words"))
        let verdicts: [(CryptoConfigurationVerdict, SecurityAction)] = [
            (.crossSigningMissingFromSecretStorage, .storeHeldSecrets(current)),
            (.backupKeyMissingFromSecretStorage, .storeHeldSecrets(current)),
            (.secretEncryptedWithNonDefaultKey(.crossSigningMaster, older), .reencryptUnderDefault(defaultKey: current, otherKey: nil, obtaining: .crossSigningMaster)),
            (.backupUntrusted, .enterRecovery(current)),
            (.backupKeyMismatchesBackupVersion, .enterRecovery(current)),
            (.noSecretStorage, .setUpRecovery(.randomKey)),
            (.secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, [older]), .removeOtherCopies(.crossSigningMaster, [older])),
            (.privateKeysMismatchPublished([]), .startVerification(.ownDevices)),
        ]

        // Act
        let started = try verdicts.map { verdict, _ -> SecurityAction? in
            let fix = try #require(KeyStorageLine(verdict).fix)
            switch SecuritySettingsView.step(for: .repair(fix), keyStorage: verdict) {
            case .begin(let action): return action
            case .sheet(let sheet): return SecurityInputSheetView.action(of: sheet, secret: "current words", older: "", randomKey: true, file: nil)
            case .setKeyBackup, nil: return nil
            }
        }
        let withOlder = SecurityInputSheetView.action(
            of: .repair(SecurityRepairOffer(CryptoConfigurationVerdict.secretEncryptedWithNonDefaultKey(.crossSigningMaster, older).repair)),
            secret: "current words", older: "older words", randomKey: true, file: nil)
        let empty = SecurityInputSheetView.action(of: .repair(.storeHeldSecrets), secret: "", older: "", randomKey: true, file: nil)

        // Assert
        for (action, (verdict, expected)) in zip(started, verdicts) {
            #expect(action == expected, "\(verdict)")
        }
        #expect(withOlder == .reencryptUnderDefault(defaultKey: current, otherKey: previous, obtaining: .crossSigningMaster))
        #expect(empty == nil)
        #expect(SecuritySettingsView.repair(of: .publicKeysNotPublished(try IntentID(bytes: Array(repeating: 3, count: 16)))) == nil)
    }

    /// `thisMacAndRecoveryControlsReachTheirActions`: Verify This Mac… asks the other devices, Enter Recovery Key… (on
    /// either row) opens the recovery entry, Accept New Identity pins the changed identity, Reset Identity… resets, Change
    /// Recovery Key… opens its sheet and Reset Key Backup… asks for the recovery key the new backup key is stored under.
    @Test func thisMacAndRecoveryControlsReachTheirActions() {
        // Arrange
        let requests: [(SecuritySlotAction, SecurityPaneStep)] = [
            (.thisMac(.verifyWithAnotherDevice), .begin(.startVerification(.ownDevices))),
            (.thisMac(.enterRecoveryKey), .sheet(.enterRecovery)),
            (.recoveryLink(.enterRecoveryKey), .sheet(.enterRecovery)),
            (.thisMac(.acceptNewIdentity), .begin(.acknowledgeIdentityChange)),
            (.thisMac(.resetIdentity), .begin(.resetIdentity)),
            (.thisMac(.setUpEncryption), .begin(.bootstrapCrossSigning)),
            (.repair(.changeRecoveryKey), .sheet(.changeRecoveryKey)),
            (.recoveryLink(.resetKeyBackup), .sheet(.resetBackup)),
        ]

        // Act
        let steps = requests.map { SecuritySettingsView.step(for: $0.0, keyStorage: .consistent) }
        let changeKey = SecurityInputSheetView.action(of: .changeRecoveryKey, secret: "", older: "", randomKey: true, file: nil)
        let reset = SecurityInputSheetView.action(of: .resetBackup, secret: "current words", older: "", randomKey: true, file: nil)
        let resetUntyped = SecurityInputSheetView.action(of: .resetBackup, secret: "", older: "", randomKey: true, file: nil)

        // Assert
        #expect(steps == requests.map(\.1))
        #expect(changeKey == .changeRecoveryKey(.randomKey))
        #expect(reset == .resetBackup(.passphrase(Passphrase("current words"))))
        #expect(resetUntyped == nil)
    }

    /// `cardWaitsWhileAnActionWaitsForConfirmation`: while Reset Identity… waits in the confirmation strip the model is
    /// busy, so the card's controls and the sheets' Continue wait; declining frees them.
    @Test func cardWaitsWhileAnActionWaitsForConfirmation() {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))
        let actions = SecurityActionModel(account: Self.account, gateway: gateway, stages: UIAStageModel(), time: ManualTimeSource().timeSource)
        let content = SecurityEncryptionContent(thisMac: ThisMacRowContent(.verified), recovery: KeyStorageLine(.consistent), keyBackup: nil)

        // Act
        let idle = actions.isBusy
        actions.begin(.resetIdentity)
        let confirming = actions.isBusy
        let card = SecurityEncryptionCard(content: content, running: nil, locked: actions.isBusy) { _ in }
        actions.decline()

        // Assert
        #expect(!idle)
        #expect(confirming)
        #expect(card.locked)
        #expect(!actions.isBusy)
        #expect(gateway.calls.isEmpty)
    }

    /// `devicesListMovesItsSelectionWithTheArrows`: Down with nothing selected selects This Mac and Up the last device;
    /// each arrow moves one row and stops at either end; an empty list keeps what it had.
    @Test func devicesListMovesItsSelectionWithTheArrows() throws {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let rows = try ["MAC", "PHONE", "LAPTOP"].map { id in
            DeviceRowContent(DeviceSession(id: try DeviceId(id), name: nil, lastSeen: now, isCurrent: id == "MAC"), verified: false, now: now)
        }

        // Act
        let first = DeviceListCard.selection(after: nil, moving: 1, in: rows)
        let last = DeviceListCard.selection(after: nil, moving: -1, in: rows)
        let down = DeviceListCard.selection(after: "MAC", moving: 1, in: rows)
        let up = DeviceListCard.selection(after: "LAPTOP", moving: -1, in: rows)
        let bottom = DeviceListCard.selection(after: "LAPTOP", moving: 1, in: rows)
        let top = DeviceListCard.selection(after: "MAC", moving: -1, in: rows)
        let empty = DeviceListCard.selection(after: "MAC", moving: 1, in: [])

        // Assert
        #expect(first == "MAC")
        #expect(last == "LAPTOP")
        #expect(down == "PHONE")
        #expect(up == "PHONE")
        #expect(bottom == "LAPTOP")
        #expect(top == "MAC")
        #expect(empty == "MAC")
    }

    /// `devicesSelectionKeepsSlacksBlue` (3.14.13): the selected device fills with Slack's `prefsNavSelected` blue and
    /// its seal turns `prefsNavSelectedText`, in a key window and in one that is not key alike (a macOS table turns the
    /// selection grey); an unselected device's seal is `securityMark`, Slack's own blue, never the system accent.
    @Test(arguments: [DesignAppearance.light, .dark])
    func devicesSelectionKeepsSlacksBlue(in appearance: DesignAppearance) throws {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let rows = try ["MAC", "PHONE"].map { id in
            DeviceRowContent(DeviceSession(id: try DeviceId(id), name: nil, lastSeen: now, isCurrent: id == "MAC"), verified: true, now: now)
        }
        let card = { (active: ControlActiveState) in
            DeviceListCard(state: .listed(rows), selection: .constant("PHONE"), offersSignOut: false, offersSignInCode: false) { _ in }
                .environment(\.controlActiveState, active).frame(width: 496)
        }

        // Act
        let grids = try [ControlActiveState.key, .inactive].map { active in
            let hosted = IncreaseContrastAndPrefsRowTests.host(card(active), in: appearance)
            defer { hosted.window.close() }
            return try PixelGrid(try GalleryRenderer.bitmap(of: hosted.view))
        }
        let fills = grids.map { $0.colour(atPoint: CGPoint(x: 300, y: DeviceListCard.rowHeight + 1 + 10)).hex }
        let first = grids[0]
        let columns = Array(936..<968)
        let lines = Array(36..<68)
        var sealInk: [UInt32] = []
        for x in columns {
            for y in lines {
                sealInk.append(first.hex(x: x, y: y))
            }
        }
        let mark = FabricColor.resolved(.securityMark, in: appearance).hex

        // Assert
        let blue = FabricColor.resolved(.prefsNavSelected, in: appearance).hex
        #expect(fills.allSatisfy { SettingsPaneListLookTests.near($0, blue, within: 3) }, "\(fills.map { String($0, radix: 16) })")
        #expect(sealInk.contains { SettingsPaneListLookTests.near($0, mark, within: 6) }, "no seal pixel in \(String(mark, radix: 16))")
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
