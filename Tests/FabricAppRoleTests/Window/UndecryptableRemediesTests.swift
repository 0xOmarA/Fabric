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
            (.verified, .loaded(.notConfigured), UndecryptableRemedies(thisMac: .verified, keyStorage: false)),
            (canVerify, .loaded(.configured), UndecryptableRemedies(thisMac: .unverified, keyStorage: true)),
            (canVerify, .notLoaded, UndecryptableRemedies(thisMac: .unverified, keyStorage: false)),
            (nobodyToVerify, .loaded(.configured), UndecryptableRemedies(thisMac: .unknown, keyStorage: true)),
            (.noIdentity, .loaded(.notConfigured), .unknown),
            (.loading, .notLoaded, .unknown),
        ]

        for (identity, recovery, expected) in cases {
            // Act
            let remedies = MainWindowController.remedies(identity: identity, recovery: recovery)

            // Assert
            #expect(remedies == expected, "\(identity), \(recovery)")
        }
    }
}
