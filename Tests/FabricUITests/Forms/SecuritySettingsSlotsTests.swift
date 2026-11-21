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

/// What Settings' security rows do (DESIGN.md 3.14.13, 3.24.6): the card's slots follow the account, and the devices
/// list reads This Mac and when each device was seen.
@MainActor
struct SecuritySettingsSlotsTests {
    /// The account the actions belong to.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// Loading, unverified and verified accounts project the recovery controls their current verdict supports.
    @Test func encryptionSlotsFollowTheAccount() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let unverified = SecurityOverview(
            identity: .thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)), recovery: .loaded(.configured),
            keyStorage: .consistent, flows: [], verifiers: [phone])
        let verified = SecurityOverview(identity: .verified, recovery: .loaded(.configured), keyStorage: .consistent, flows: [])
        let offElsewhere = SecurityOverview(
            identity: .verified, recovery: .loaded(.configured), keyStorage: .backupDisabledByPreference, flows: [],
            backup: KeyBackupFacts(choice: .disabled(.anotherDevice), activity: .notBackingUp))

        // Act
        let waitingMac = EncryptionRows.thisMac(nil)
        let waitingRecovery = EncryptionRows.recovery(nil)
        let needsVerification = EncryptionRows.thisMac(unverified)
        let whileUnverified = EncryptionRows.recovery(unverified)
        let afterVerification = EncryptionRows.recovery(verified)
        let disabled = EncryptionRows.backup(offElsewhere)

        // Assert
        #expect(waitingMac.line == SecurityPaneCopy.loading && waitingMac.button == nil)
        #expect(waitingRecovery.line == SecurityPaneCopy.recoveryLoading && waitingRecovery.button == nil)
        #expect(needsVerification.button == .action(PrivacyCopy.verifyMac, .startVerification(.ownDevices)))
        #expect(whileUnverified.button == nil)
        #expect(whileUnverified.link == .sheet(SecurityCopy.enterRecovery, .enterRecovery))
        #expect(afterVerification.button == .sheet(SecurityCopy.changeRecoveryKey, .changeRecoveryKey))
        #expect(disabled.toggle?.isOn == false)
        #expect(disabled.line == PrivacyCopy.backupOffElsewhere)
    }

    /// The security sheets build their actions from what was typed: Change Recovery Key… makes a new key, Reset Key Backup…
    /// resets with the key or passphrase typed and waits while nothing is, and a repair that re-encrypts under the default
    /// key takes the older key when one is given; an empty repair sheet starts nothing.
    @Test func securitySheetsBuildTheirActions() throws {
        // Arrange
        let older = try SecretStorageKeyId("older")
        let current = RecoveryEntry.passphrase(Passphrase("current words"))
        let previous = RecoveryEntry.passphrase(Passphrase("older words"))
        let reencrypt = SecurityInputSheet.repair(
            SecurityRepairOffer(CryptoConfigurationVerdict.secretEncryptedWithNonDefaultKey(.crossSigningMaster, older).repair))

        // Act
        let changeKey = SecurityInputSheetView.action(of: .changeRecoveryKey, secret: "", repeated: "", older: "", randomKey: true, file: nil)
        let reset = SecurityInputSheetView.action(of: .resetBackup, secret: "current words", repeated: "", older: "", randomKey: true, file: nil)
        let resetUntyped = SecurityInputSheetView.action(of: .resetBackup, secret: "", repeated: "", older: "", randomKey: true, file: nil)
        let withOlder = SecurityInputSheetView.action(of: reencrypt, secret: "current words", repeated: "", older: "older words", randomKey: true, file: nil)
        let empty = SecurityInputSheetView.action(of: .repair(.storeHeldSecrets), secret: "", repeated: "", older: "", randomKey: true, file: nil)

        // Assert
        #expect(changeKey == .changeRecoveryKey(.randomKey))
        #expect(reset == .resetBackup(current))
        #expect(resetUntyped == nil)
        #expect(withOlder == .reencryptUnderDefault(defaultKey: current, otherKey: previous, obtaining: .crossSigningMaster))
        #expect(empty == nil)
    }

    /// `cardWaitsWhileAnActionWaitsForConfirmation`: while Reset Identity… waits in the confirmation strip the model is
    /// busy, so the card's controls and the sheets' Continue wait; declining frees them.
    @Test func cardWaitsWhileAnActionWaitsForConfirmation() throws {
        // Arrange
        let gateway = ScriptedSecurityGateway(returning: .completed(.done))
        let actions = SecurityActionModel(account: Self.account, gateway: gateway, stages: UIAStageModel(time: ManualTimeSource().timeSource), time: ManualTimeSource().timeSource)
        let account = SettingsAccount(key: Self.account, userId: try UserId("@fixture:example.org"), displayName: nil, access: .member)
        let facts = PrivacyFacts(account: account, server: "example.org", allowInvitations: nil, blocked: nil, sharingPolicy: nil)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: actions) { _ in }
        let card = EncryptionCard(model: model, guest: false) { _ in }

        // Act
        let idle = actions.isBusy
        actions.begin(.resetIdentity)
        let confirming = actions.isBusy
        let locked = card.status.isBusy
        actions.decline()
        let unlocked = !card.status.isBusy

        // Assert
        #expect(!idle)
        #expect(confirming)
        #expect(locked && unlocked)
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

    /// Settings › Devices draws its rows from the sessions it lists (3.24.3): an old session of this Mac keeps its note
    /// after its ID, and a session the listing found cross-signed carries the seal while the others do not.
    @Test func devicesRowsCarryTheOldSessionNoteAndTheListingsSeal() throws {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let old = DeviceSession(id: try DeviceId("OLD"), name: nil, lastSeen: nil, isCurrent: false, origin: .oldSessionOfThisMac(serverListsIt: true))
        let signed = DeviceSession(id: try DeviceId("PHONE"), name: UserText("Phone"), lastSeen: now - 60, isCurrent: false).verified(true)
        let unsigned = signed.verified(false)

        // Act
        let rows = [old, signed, unsigned].map { DeviceRowContent($0, verified: $0.isVerified, now: now, locale: Locale(identifier: "en_US")) }

        // Assert
        #expect(rows.first?.detail == "OLD · " + SessionsCopy.oldSession)
        #expect(rows.map(\.isVerified) == [false, true, false])
        #expect(signed.id == unsigned.id && signed.name == unsigned.name && signed.lastSeen == unsigned.lastSeen)
    }
}
