import FabricAppRole
import FabricCore
import FabricE2EE
import FabricUI
import Testing

/// The remedies the window gives the timeline's unreadable rows from the account's security overview: this Mac can be
/// verified only while another device can verify it, it is verified once cross-signed, and nothing is known while the
/// overview loads or the account has no identity; key storage counts only once read as configured.
@MainActor
struct UndecryptableRemediesTests {
    /// Each identity and key-storage state gives its remedies.
    @Test func eachSecurityStateGivesItsRemedies() throws {
        // Arrange
        let canVerify = OwnIdentityState.thisDeviceUnverified(VerificationOptions(verifiers: [try DeviceId("PHONE")], recovery: .configured))
        let nobodyToVerify = OwnIdentityState.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured))
        let cases: [(OwnIdentityState, SecretStorageState, UndecryptableRemedies)] = [
            (.verified, .loaded(.configured), UndecryptableRemedies(thisMac: .verified, keyStorage: true)),
            (.verified, .loaded(.notConfigured), UndecryptableRemedies(thisMac: .verified, keyStorage: false, noKeyStorage: true)),
            (canVerify, .loaded(.configured), UndecryptableRemedies(thisMac: .unverified, keyStorage: true)),
            (canVerify, .notLoaded, UndecryptableRemedies(thisMac: .unverified, keyStorage: false)),
            (nobodyToVerify, .loaded(.configured), UndecryptableRemedies(thisMac: .unknown, keyStorage: true)),
            (.noIdentity, .loaded(.notConfigured), UndecryptableRemedies(thisMac: .unknown, keyStorage: false, noKeyStorage: true)),
            (.loading, .notLoaded, .unknown),
        ]

        for (identity, recovery, expected) in cases {
            // Act
            let remedies = MainWindowController.remedies(identity: identity, recovery: recovery, keys: .backupKeyNotHeld)

            // Assert
            #expect(remedies == expected, "\(identity), \(recovery)")
        }
    }

    /// A Mac that holds every key of the account's storage gains nothing from the recovery key; one that lacks the
    /// backup's key does.
    @Test func theRecoveryKeyIsARemedyOnlyWhereThisMacLacksKeys() {
        // Arrange
        let configured = SecretStorageState.loaded(.configured)

        // Act
        let holding = MainWindowController.remedies(identity: .verified, recovery: configured, keys: .consistent)
        let lacking = MainWindowController.remedies(identity: .verified, recovery: configured, keys: .backupKeyNotHeld)

        // Assert
        #expect(holding == UndecryptableRemedies(thisMac: .verified, keyStorage: false))
        #expect(lacking == UndecryptableRemedies(thisMac: .verified, keyStorage: true))
    }

    /// A verified Mac keeps the recovery offer for a trusted backup whose key is missing.
    @Test func theRecoveryKeyIsOfferedOnlyWhereItRestores() {
        // Arrange
        let configured = SecretStorageState.loaded(.configured)
        let others: [CryptoConfigurationVerdict] = [
            .loading, .consistent, .noSecretStorage, .crossSigningMissingFromSecretStorage, .backupKeyMissingFromSecretStorage,
            .backupKeyMismatchesBackupVersion, .backupUntrusted, .backupDisabledByPreference, .privateKeysMismatchPublished([]),
        ]

        // Act
        let restoring = MainWindowController.remedies(identity: .verified, recovery: configured, keys: .backupKeyNotHeld)
        let offered = others.filter { MainWindowController.remedies(identity: .verified, recovery: configured, keys: $0).keyStorage }

        // Assert
        #expect(restoring.keyStorage)
        #expect(offered.isEmpty, "the recovery key was offered where it restores nothing: \(offered)")
    }

    /// A new Mac can use its recovery key to establish trust in the backup after verification was skipped.
    @Test func aNewMacCanOfferRecoveryBeforeTrustingTheBackup() {
        // Arrange
        let recovery = SecretStorageState.loaded(.configured)
        let newMac = OwnIdentityState.thisDeviceUnverified(VerificationOptions(verifiers: [], recovery: .configured))

        // Act
        let offered = MainWindowController.remedies(identity: newMac, recovery: recovery, keys: .backupUntrusted, backupKeyInDefaultStorage: true)
        let withoutCopy = MainWindowController.remedies(identity: newMac, recovery: recovery, keys: .backupUntrusted, backupKeyInDefaultStorage: false)
        let disabled = MainWindowController.remedies(identity: newMac, recovery: recovery, keys: .backupDisabledByPreference, backupKeyInDefaultStorage: true)
        let verified = MainWindowController.remedies(identity: .verified, recovery: recovery, keys: .backupUntrusted, backupKeyInDefaultStorage: true)

        // Assert
        #expect(UndecryptableText.fix(of: .sentBeforeThisDevice, remedies: offered) == .restoreFromRecoveryKey)
        #expect(!withoutCopy.keyStorage)
        #expect(!disabled.keyStorage)
        #expect(!verified.keyStorage)
    }
}
