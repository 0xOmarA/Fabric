import FabricAppRole
import FabricCore
import FabricE2EE
import FabricUI
import Testing

/// The remedies the window gives the timeline's unreadable rows from the account's security overview: this Mac can be
/// verified only while another device can verify it, it is verified once cross-signed, and nothing is known while the
/// overview loads or the account has no identity; key storage counts only once read as configured.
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

    /// The recovery key is offered only where it brings message keys: a trusted backup whose key is in key storage and
    /// not held here. Every other verdict of an account with recovery set up (no backup key in storage, an untrusted or
    /// turned-off backup, a key that opens no version, the identity's repairs, still loading) offers no restore, which
    /// would bring nothing (the review of 2026-11-18, finding 1).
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
}
