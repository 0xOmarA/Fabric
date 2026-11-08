import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import Testing

/// The words and controls of Settings › Privacy & Security's encryption rows and of the own-device request line
/// (DESIGN.md 3.14.8, 3.14.11, 3.14.12): each comes from the one fact it reads, so a wrong mapping shows the user a line
/// or a fix that does not match their account.
struct SecuritySettingsRowsTests {
    /// `keyStorageLineAndRepairFollowTheVerdict`: every verdict gives its own sentence and at most one fix, and Reset Key
    /// Backup… sits beside the fix only for the two backup verdicts; a backup turned off by preference reads as set up
    /// with no fix.
    @Test func keyStorageLineAndRepairFollowTheVerdict() throws {
        // Arrange
        let key = try SecretStorageKeyId("k1")
        let expected: [(CryptoConfigurationVerdict, String, KeyStorageFix?, Bool)] = [
            (.consistent, "Recovery is set up.", nil, false),
            (.backupDisabledByPreference, "Recovery is set up.", nil, false),
            (.noSecretStorage, "Recovery isn't set up.", .setUpRecovery, false),
            (.crossSigningMissingFromSecretStorage, "Your recovery key doesn't hold all your keys yet.", .finishSettingUp, false),
            (.backupKeyMissingFromSecretStorage, "Your recovery key doesn't hold all your keys yet.", .finishSettingUp, false),
            (.secretEncryptedWithNonDefaultKey(.crossSigningMaster, key), "Some keys are stored under an older recovery key.", .updateRecovery, false),
            (.secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, [key]), "Copies of your keys are also stored under another key.", .removeOtherCopies, false),
            (.backupKeyMismatchesBackupVersion, "Key backup can't be trusted on this Mac.", .enterRecoveryKey, true),
            (.backupUntrusted, "Key backup can't be trusted on this Mac.", .enterRecoveryKey, true),
            (.publicKeysNotPublished(try IntentID(bytes: Array(repeating: 7, count: 16))), "Setting up encryption didn't finish.", .finishSettingUp, false),
            (.privateKeysMismatchPublished([]), "Your identity was reset on another device.", .verifyThisMac, false),
        ]

        // Act
        let lines = expected.map { KeyStorageLine($0.0) }
        let loading = KeyStorageLine(.loading)

        // Assert
        for (line, (verdict, sentence, fix, reset)) in zip(lines, expected) {
            #expect(line.sentence == sentence, "\(verdict)")
            #expect(line.fix == fix, "\(verdict)")
            #expect(line.offersBackupReset == reset, "\(verdict)")
            #expect(line.sentence.hasSuffix("."), "\(verdict)")
            #expect(!line.isLoading, "\(verdict)")
        }
        #expect(loading.isLoading)
        #expect(loading.fix == nil)
        #expect(!loading.offersBackupReset)
    }

    /// `keyBackupCheckboxFollowsThePreference`: a stored `enabled` checks the box and a stored `disabled` clears it
    /// whatever the backup does; an unset choice checks it only while Fabric backs up; the help line always reports what
    /// the backup does, except after another device turned it off.
    @Test func keyBackupCheckboxFollowsThePreference() {
        // Arrange
        let cases: [(KeyBackupChoice, KeyBackupActivity, Bool, String)] = [
            (.enabled, .upToDate, true, "Message keys are backed up to your server."),
            (.enabled, .notBackingUp, true, "Message keys aren't backed up."),
            (.enabled, .backingUp(remaining: 120), true, "Backing up… 120 keys left."),
            (.disabled(.thisMac), .notBackingUp, false, "Message keys aren't backed up."),
            (.disabled(.anotherDevice), .notBackingUp, false, "Key backup was turned off on another device."),
            (.unset, .upToDate, true, "Message keys are backed up to your server."),
            (.unset, .backingUp(remaining: 1), true, "Backing up… 1 key left."),
            (.unset, .notBackingUp, false, "Message keys aren't backed up."),
        ]

        // Act
        let rows = cases.map { KeyBackupRowContent(choice: $0.0, activity: $0.1) }

        // Assert
        for (row, (choice, activity, checked, help)) in zip(rows, cases) {
            #expect(row.isChecked == checked, "\(choice), \(activity)")
            #expect(row.help == help, "\(choice), \(activity)")
        }
    }

    /// Fabric backs up only to a known version this Mac trusts while the stored choice is not `disabled`, and the
    /// pending count tells "backing up" from "up to date".
    @Test func keyBackupRunsOnlyToATrustedKnownVersionNotTurnedOff() throws {
        // Arrange
        let authData = JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))]))
        let known = BackupVersionKnowledge.known(try KnownBackupVersion(version: try BackupVersion("1"), rawAuthData: authData.encoded()))
        let generation = try BackupGeneration(1)
        func state(_ version: BackupVersionKnowledge, _ trust: BackupTrustCode, _ preference: FabricE2EE.BackupPreference) -> BackupState {
            BackupState(version: version, trust: trust, generation: generation, preference: preference)
        }

        // Act
        let trusted = KeyBackupActivity(state(known, .signedByMaster, .unset), pendingUploads: 0)
        let pending = KeyBackupActivity(state(known, .keyMatchesTrustedKey, .enabled), pendingUploads: 120)
        let untrusted = KeyBackupActivity(state(known, .untrusted, .enabled), pendingUploads: 120)
        let turnedOff = KeyBackupActivity(state(known, .signedByMaster, .disabled), pendingUploads: 0)
        let absent = KeyBackupActivity(state(.confirmedAbsent, .notApplicable, .enabled), pendingUploads: 0)

        // Assert
        #expect(trusted == .upToDate)
        #expect(pending == .backingUp(remaining: 120))
        #expect(untrusted == .notBackingUp)
        #expect(turnedOff == .notBackingUp)
        #expect(absent == .notBackingUp)
    }

    /// The This Mac row: an unverified Mac and a changed own identity offer Verify This Mac…; a verified Mac offers
    /// only Reset Identity… as the quiet link; an account with no identity offers Set Up Encryption…; the first read
    /// waits with no control.
    @Test func thisMacRowFollowsTheIdentityState() throws {
        // Arrange
        let options = VerificationOptions(verifiers: [], recovery: .notConfigured)

        // Act
        let unverified = ThisMacRowContent(.thisDeviceUnverified(options))
        let verified = ThisMacRowContent(.verified)
        let none = ThisMacRowContent(.noIdentity)
        let loading = ThisMacRowContent(.loading)

        // Assert
        #expect(unverified.sentence == "This Mac isn't verified.")
        #expect(unverified.button == .verifyThisMac)
        #expect(unverified.link == nil)
        #expect(verified.sentence == "This Mac is verified.")
        #expect(verified.button == nil)
        #expect(verified.link == .resetIdentity)
        #expect(none.button == .setUpEncryption)
        #expect(loading.isLoading)
        #expect(loading.button == nil && loading.link == nil)
        #expect(ThisMacAction.verifyThisMac.title == "Verify This Mac…")
    }

    /// The own-device line (3.14.8): a named device with a supported method reads "“Work iPhone” wants to verify." with
    /// Verify…; without a name "Your other device"; with no supported method the line's own wording with Ignore, and the
    /// tooltip holds 3.14.7's whole sentence; the name is apart from the rest so only it truncates.
    @Test func ownDeviceRequestLineWordsFollowTheNameAndTheMethods() {
        // Arrange
        let name = "Work iPhone"

        // Act
        let supported = OwnDeviceRequestLine(deviceName: name, methods: .supported)
        let unnamed = OwnDeviceRequestLine(deviceName: nil, methods: .supported)
        let unsupported = OwnDeviceRequestLine(deviceName: name, methods: .unsupported)

        // Assert
        #expect(supported.sentence == "“Work iPhone” wants to verify.")
        #expect(supported.name == name)
        #expect(supported.rest == " wants to verify.")
        #expect(supported.action == .verify)
        #expect(supported.action.title == "Verify…")
        #expect(supported.help == "“Work iPhone” wants to verify.")
        #expect(supported.glyph == .phone)
        #expect(unnamed.sentence == "Your other device wants to verify.")
        #expect(unnamed.name == nil)
        #expect(unsupported.sentence == "“Work iPhone” wants to verify, but Fabric doesn't support its methods.")
        #expect(unsupported.action == .ignore)
        #expect(unsupported.help == "Your other device “Work iPhone” wants to verify, but it doesn't offer a method Fabric supports.")
        #expect(supported.restWithoutName == "Wants to verify.")
    }

    /// Device glyphs come from the words of the display name: phones and tablets take the phone, Mac laptops the
    /// laptop, anything else (unnamed included) the desktop.
    @Test func deviceGlyphFollowsTheDisplayName() {
        // Arrange
        let names: [(String?, DeviceGlyph)] = [
            ("Element on Pixel 8", .phone), ("Ava's iPad", .phone), ("Fabric on MacBook Air", .laptop), ("Work laptop", .laptop),
            ("Fabric on Studio", .desktop), (nil, .desktop),
        ]

        // Act
        let glyphs = names.map { DeviceGlyph(name: $0.0) }

        // Assert
        #expect(glyphs == names.map(\.1))
    }
}
