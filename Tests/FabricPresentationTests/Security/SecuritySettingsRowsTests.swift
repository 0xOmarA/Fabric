import FabricCore
import FabricCrypto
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
    /// `keyStorageLineAndRepairFollowTheVerdict`: every verdict gives its own sentence and at most one fix; Reset Key
    /// Backup… is the link only for the backup verdicts and the backup key stored only under an older recovery key; recovery that is set up (a backup turned off by preference
    /// included) offers Change Recovery Key… with Enter Recovery Key… as its link; an unfinished setup, whose repair no
    /// action performs, offers no button.
    @Test func keyStorageLineAndRepairFollowTheVerdict() throws {
        // Arrange
        let key = try SecretStorageKeyId("k1")
        let expected: [(CryptoConfigurationVerdict, String, KeyStorageFix?, KeyStorageLink?)] = [
            (.consistent, "Recovery is set up.", .changeRecoveryKey, .enterRecoveryKey),
            (.backupDisabledByPreference, "Recovery is set up.", .changeRecoveryKey, .enterRecoveryKey),
            (.noSecretStorage, "Recovery isn't set up.", .setUpRecovery, nil),
            (.crossSigningMissingFromSecretStorage, "Your recovery key doesn't hold all your keys yet.", .finishSettingUp, nil),
            (.backupKeyMissingFromSecretStorage, "Your recovery key doesn't hold all your keys yet.", .finishSettingUp, nil),
            (.secretEncryptedWithNonDefaultKey(.crossSigningMaster, key), "Some keys are stored under an older recovery key.", .updateRecovery, nil),
            (.secretEncryptedWithNonDefaultKey(.megolmBackupV1, key), "Some keys are stored under an older recovery key.", .updateRecovery, .resetKeyBackup),
            (.secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, [key]), "Copies of your keys are also stored under another key.", .removeOtherCopies, nil),
            (.backupKeyMismatchesBackupVersion, "Key backup can't be trusted on this Mac.", .enterRecoveryKey, .resetKeyBackup),
            (.backupUntrusted, "Key backup can't be trusted on this Mac.", .enterRecoveryKey, .resetKeyBackup),
            (.backupKeyNotHeld, "This Mac doesn't have your key backup's key yet.", .enterRecoveryKey, .resetKeyBackup),
            (.publicKeysNotPublished(try IntentID(bytes: Array(repeating: 7, count: 16))), "Setting up encryption didn't finish.", nil, nil),
            (.privateKeysMismatchPublished([]), "Your identity was reset on another device.", .verifyThisMac, nil),
        ]

        // Act
        let lines = expected.map { KeyStorageLine($0.0) }
        let loading = KeyStorageLine(.loading)

        // Assert
        for (line, (verdict, sentence, fix, link)) in zip(lines, expected) {
            #expect(line.sentence == sentence, "\(verdict)")
            #expect(line.fix == fix, "\(verdict)")
            #expect(line.link == link, "\(verdict)")
            #expect(line.sentence.hasSuffix("."), "\(verdict)")
            #expect(!line.isLoading, "\(verdict)")
        }
        #expect(loading.isLoading)
        #expect(loading.fix == nil)
        #expect(loading.link == nil)
    }

    /// `recoveryRowFollowsThisMac`: the Recovery row beside the This Mac row. On a Mac that is not verified yet the two
    /// backup verdicts (the verdict such a Mac gets whenever the account has a backup) wait for this Mac with no repair and
    /// no Reset Key Backup…, and wait with it while it loads; on a verified Mac they keep their line, Enter Recovery Key…
    /// and Reset Key Backup…. The identity-reset line offers Verify This Mac… only when a device can verify this Mac and
    /// the This Mac row does not offer it already. Over every state and verdict, no control shows twice across the two
    /// rows, Reset Key Backup… never shows beside an unverified Mac, and Verify This Mac… never shows without a verifier.
    @Test func recoveryRowFollowsThisMac() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let change = IdentityChange(
            previous: try Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31)),
            current: try Ed25519PublicKey(validating: [
                0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07, 0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23,
                0x25, 0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07, 0x51, 0x1a,
            ]), previousStanding: .pinned)
        let key = try SecretStorageKeyId("k1")
        let identities: [(OwnIdentityState, [DeviceId])] = [
            (.loading, []), (.noIdentity, []), (.verified, []), (.verified, [phone]), (.identityChanged(change), []), (.identityChanged(change), [phone]),
            (.thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)), [phone]),
            (.thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .notConfigured)), [phone]),
            (.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)), []),
            (.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .notConfigured)), []),
        ]
        let verdicts: [CryptoConfigurationVerdict] = [
            .consistent, .backupDisabledByPreference, .noSecretStorage, .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage,
            .secretEncryptedWithNonDefaultKey(.crossSigningMaster, key), .secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, [key]),
            .backupKeyMismatchesBackupVersion, .backupUntrusted, .publicKeysNotPublished(try IntentID(bytes: Array(repeating: 7, count: 16))),
            .privateKeysMismatchPublished([]), .backupKeyNotHeld, .secretEncryptedWithNonDefaultKey(.megolmBackupV1, key),
        ]
        let unverifiedBoth = identities[6]
        let unverifiedRecovery = identities[8]

        // Act
        let untrustedBoth = KeyStorageLine(.backupUntrusted, beside: unverifiedBoth.0, verifiers: unverifiedBoth.1)
        let untrustedRecovery = KeyStorageLine(.backupUntrusted, beside: unverifiedRecovery.0, verifiers: unverifiedRecovery.1)
        let mismatchChanged = KeyStorageLine(.backupKeyMismatchesBackupVersion, beside: .identityChanged(change), verifiers: [])
        let untrustedLoading = KeyStorageLine(.backupUntrusted, beside: .loading, verifiers: [])
        let untrustedVerified = KeyStorageLine(.backupUntrusted, beside: .verified, verifiers: [])
        let resetNoVerifier = KeyStorageLine(.privateKeysMismatchPublished([]), beside: .identityChanged(change), verifiers: [])
        let resetVerifier = KeyStorageLine(.privateKeysMismatchPublished([]), beside: .identityChanged(change), verifiers: [phone])
        let resetUnverified = KeyStorageLine(.privateKeysMismatchPublished([]), beside: unverifiedBoth.0, verifiers: unverifiedBoth.1)
        let consistentUnverified = KeyStorageLine(.consistent, beside: unverifiedBoth.0, verifiers: unverifiedBoth.1)
        let consistentVerified = KeyStorageLine(.consistent, beside: .verified, verifiers: [])

        // Assert
        for line in [untrustedBoth, untrustedRecovery, mismatchChanged] {
            #expect(line.sentence == "Key backup will work once this Mac is verified.")
            #expect(line.fix == nil)
            #expect(line.link == nil)
        }
        #expect(untrustedLoading.isLoading)
        #expect(untrustedVerified == KeyStorageLine(.backupUntrusted))
        #expect(untrustedVerified.fix == .enterRecoveryKey && untrustedVerified.link == .resetKeyBackup)
        #expect(resetNoVerifier.sentence == "Your identity was reset on another device.")
        #expect(resetNoVerifier.fix == nil)
        #expect(resetVerifier.fix == .verifyThisMac)
        #expect(resetUnverified.fix == nil)
        #expect(consistentUnverified.sentence == "Recovery is set up.")
        #expect(consistentUnverified.fix == nil && consistentUnverified.link == nil)
        #expect(consistentVerified.fix == .changeRecoveryKey && consistentVerified.link == .enterRecoveryKey)
        for (identity, verifiers) in identities {
            for verdict in verdicts {
                let thisMac = ThisMacRowContent(identity)
                let line = KeyStorageLine(verdict, beside: identity, verifiers: verifiers)
                let titles = [thisMac.button?.title].compactMap { $0 } + thisMac.links.map(\.title) + [line.fix?.title, line.link?.title].compactMap { $0 }
                #expect(Set(titles).count == titles.count, "\(identity), \(verdict): \(titles)")
                if case .thisDeviceUnverified = identity {
                    #expect(line.link != .resetKeyBackup, "\(identity), \(verdict)")
                }
                if verifiers.isEmpty {
                    #expect(!titles.contains("Verify This Mac…"), "\(identity), \(verdict)")
                }
            }
        }
    }

    /// `recoveryFixesNeedAVerifiedMac`: Set Up Recovery…, Change Recovery Key… and Finish Setting Up… write secret storage
    /// with this Mac's cross-signing keys, which a Mac holds only once verified, so beside any other This Mac row none of
    /// them shows (it could only end in "This device does not hold the keys this needs"): a Mac without recovery reads
    /// that recovery waits for it, the others keep their sentence with no button, and while this Mac is read they wait.
    /// Beside a verified Mac each keeps its fix; Update Recovery… and Remove Other Copies…, which need no held identity,
    /// show beside every Mac.
    @Test func recoveryFixesNeedAVerifiedMac() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let change = IdentityChange(
            previous: try Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31)),
            current: try Ed25519PublicKey(validating: [
                0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07, 0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23,
                0x25, 0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07, 0x51, 0x1a,
            ]), previousStanding: .pinned)
        let key = try SecretStorageKeyId("k1")
        let notVerified: [OwnIdentityState] = [
            .noIdentity, .identityChanged(change), .thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)),
            .thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .notConfigured)),
        ]
        let writing: [(CryptoConfigurationVerdict, String)] = [
            (.noSecretStorage, "Recovery can be set up once this Mac is verified."), (.consistent, "Recovery is set up."),
            (.backupDisabledByPreference, "Recovery is set up."),
            (.crossSigningMissingFromSecretStorage, "Your recovery key doesn't hold all your keys yet."),
            (.backupKeyMissingFromSecretStorage, "Your recovery key doesn't hold all your keys yet."),
        ]
        let other: [(CryptoConfigurationVerdict, KeyStorageFix)] = [
            (.secretEncryptedWithNonDefaultKey(.crossSigningMaster, key), .updateRecovery),
            (.secretAlsoEncryptedUnderOtherKeys(.crossSigningMaster, [key]), .removeOtherCopies),
        ]

        // Act
        let unverifiedLines = notVerified.map { identity in writing.map { KeyStorageLine($0.0, beside: identity, verifiers: [phone]) } }
        let verifiedLines = writing.map { KeyStorageLine($0.0, beside: .verified, verifiers: []) }
        let loadingLines = writing.map { KeyStorageLine($0.0, beside: .loading, verifiers: []) }
        let otherLines = notVerified.map { identity in other.map { KeyStorageLine($0.0, beside: identity, verifiers: [phone]) } }

        // Assert
        for (identity, lines) in zip(notVerified, unverifiedLines) {
            for (line, (verdict, sentence)) in zip(lines, writing) {
                #expect(line.sentence == sentence, "\(identity), \(verdict)")
                #expect(line.fix == nil, "\(identity), \(verdict): \(String(describing: line.fix))")
                #expect(!line.isLoading, "\(identity), \(verdict)")
            }
        }
        #expect(verifiedLines.map(\.fix) == [.setUpRecovery, .changeRecoveryKey, .changeRecoveryKey, .finishSettingUp, .finishSettingUp])
        #expect(loadingLines.allSatisfy { $0.isLoading && $0.fix == nil })
        for (identity, lines) in zip(notVerified, otherLines) {
            #expect(lines.map(\.fix) == other.map(\.1), "\(identity)")
        }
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

    /// `thisMacRowKeepsEveryWayToRecover`: an unverified Mac offers Verify This Mac… only when another of the account's
    /// devices can verify it, the recovery key whenever secret storage exists (as the button when no device can verify),
    /// and Reset Identity… always, so a user with neither keeps a way out; a changed own identity offers Accept New
    /// Identity; a verified Mac offers Reset Identity… as the link; an account with no identity offers Set Up
    /// Encryption…; the first read waits with no control.
    @Test func thisMacRowKeepsEveryWayToRecover() throws {
        // Arrange
        let phone = try DeviceId("PHONE")
        let change = IdentityChange(
            previous: try Ed25519PublicKey(validating: [0x58] + Array(repeating: 0x66, count: 31)),
            current: try Ed25519PublicKey(validating: [
                0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07, 0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23,
                0x25, 0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07, 0x51, 0x1a,
            ]), previousStanding: .pinned)

        // Act
        let both = ThisMacRowContent(.thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .configured)))
        let deviceOnly = ThisMacRowContent(.thisDeviceUnverified(VerificationOptions(verifiers: [phone], recovery: .notConfigured)))
        let recoveryOnly = ThisMacRowContent(.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured)))
        let neither = ThisMacRowContent(.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .notConfigured)))
        let changed = ThisMacRowContent(.identityChanged(change))
        let verified = ThisMacRowContent(.verified)
        let none = ThisMacRowContent(.noIdentity)
        let loading = ThisMacRowContent(.loading)

        // Assert
        #expect(both.sentence == "This Mac isn't verified.")
        #expect(both.button == .verifyWithAnotherDevice)
        #expect(both.links == [.enterRecoveryKey, .resetIdentity])
        #expect(deviceOnly.button == .verifyWithAnotherDevice)
        #expect(deviceOnly.links == [.resetIdentity])
        #expect(recoveryOnly.button == .enterRecoveryKey)
        #expect(recoveryOnly.links == [.resetIdentity])
        #expect(neither.button == nil)
        #expect(neither.links == [.resetIdentity])
        #expect(changed.sentence == "Your identity changed on another device.")
        #expect(changed.button == .acceptNewIdentity)
        #expect(changed.links == [.resetIdentity])
        #expect(verified.sentence == "This Mac is verified.")
        #expect(verified.button == nil)
        #expect(verified.links == [.resetIdentity])
        #expect(none.button == .setUpEncryption)
        #expect(none.links.isEmpty)
        #expect(loading.isLoading)
        #expect(loading.button == nil && loading.links.isEmpty)
        #expect(ThisMacAction.verifyWithAnotherDevice.title == "Verify This Mac…")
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
        #expect(supported.namelessForms == ["Wants to verify."])
        #expect(supported.namedRests == [" wants to verify."])
        #expect(unsupported.namedRests == [" wants to verify, but Fabric doesn't support its methods.", " wants to verify, but Fabric can't."])
        #expect(unsupported.namelessForms == ["Wants to verify, but Fabric can't.", "Fabric can't verify it.", "Can't verify."])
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
