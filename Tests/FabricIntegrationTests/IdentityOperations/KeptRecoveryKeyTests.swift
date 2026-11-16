import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricWork
import Foundation
import Testing

/// The recovery key an identity operation made and showed once is kept sealed in its journal row after it succeeded,
/// until the person confirms they saved it (A9: a first-run page left with Later while the key was being made dropped
/// the key, and recovery stayed set up with a key nobody had seen). Against tuwunel, with the server's secret storage
/// mirrored into the store as sync would bring it.
extension IdentityOperationTests {
    /// Set Up Recovery with a random key succeeds: the store keeps exactly the key it made, offered once the default key
    /// it opens is synced; a confirmation naming another key forgets nothing; the right confirmation forgets it, and a
    /// second confirmation changes nothing.
    @Test
    func aMadeRecoveryKeyIsKeptUntilTheConfirmationNamesIt() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let beforeSync = try await scenario.device.keptRecoveryKey()
            try await scenario.device.mirrorAccountData(from: scenario.server, as: scenario.alice)
            let operations = scenario.device.operations

            // Act
            let kept = try await scenario.device.keptRecoveryKey()
            let other = RecoveryKeyText(SecretStorageKey.generate().recoveryKey.revealForRecovery())
            let wrong = try await scenario.device.write { txn throws(StoreFailure) in try operations.confirmKeptRecoveryKey(other, in: &txn) }
            let afterWrong = try await scenario.device.keptRecoveryKey()
            let right = try await scenario.device.write { txn throws(StoreFailure) in
                try operations.confirmKeptRecoveryKey(identity.recoveryKey, in: &txn)
            }
            let afterRight = try await scenario.device.keptRecoveryKey()
            let again = try await scenario.device.write { txn throws(StoreFailure) in
                try operations.confirmKeptRecoveryKey(identity.recoveryKey, in: &txn)
            }

            // Assert
            #expect(beforeSync == .none, "a key whose default has not been synced is not offered yet")
            #expect(kept == .awaitingConfirmation(identity.recoveryKey))
            #expect(!wrong)
            #expect(afterWrong == kept)
            #expect(right)
            #expect(afterRight == .none)
            #expect(!again)
        }
    }

    /// Change Recovery Key to a new random key replaces the kept key by the new one, and a change to a passphrase key
    /// keeps none: the earlier key opens nothing any more, and the person typed the passphrase. A confirmation naming a
    /// forgotten key finds nothing to forget.
    @Test
    func aNewRecoveryKeyReplacesTheKeptOneAndAPassphraseKeepsNone() async throws {
        try await IdentityScenario.with { scenario in
            // Arrange
            let identity = try await scenario.establishIdentity()
            let operations = scenario.device.operations
            let change = try PreparedIdentityOperation.changeRecoveryKey(to: .random)
            let newKey = try #require(change.recoveryKey)

            // Act
            let changed = try await scenario.settled(try await scenario.device.perform(change))
            try await scenario.device.mirrorAccountData(from: scenario.server, as: scenario.alice)
            let afterChange = try await scenario.device.keptRecoveryKey()
            let oldKept = try await scenario.device.write { txn throws(StoreFailure) in
                try operations.confirmKeptRecoveryKey(identity.recoveryKey, in: &txn)
            }
            let toPassphrase = try PreparedIdentityOperation.changeRecoveryKey(to: .passphrase(Passphrase("correct horse battery staple")))
            let passphrased = try await scenario.settled(try await scenario.device.perform(toPassphrase))
            try await scenario.device.mirrorAccountData(from: scenario.server, as: scenario.alice)
            let afterPassphrase = try await scenario.device.keptRecoveryKey()
            let newKept = try await scenario.device.write { txn throws(StoreFailure) in try operations.confirmKeptRecoveryKey(newKey, in: &txn) }

            // Assert
            #expect(changed == .succeeded)
            #expect(afterChange == .awaitingConfirmation(newKey))
            #expect(!oldKept, "the replaced key is forgotten")
            #expect(passphrased == .succeeded)
            #expect(afterPassphrase == .none)
            #expect(!newKept, "a passphrase change forgets the random key kept before it")
        }
    }
}

extension IdentityDevice {
    /// The identity operations over the device's kinds.
    var operations: IdentityOperations {
        IdentityOperations(kinds: kinds)
    }

    /// The kept recovery key as the security overview reads it.
    func keptRecoveryKey() async throws -> KeptRecoveryKey {
        try await store.read { txn throws(StoreFailure) in try IdentityOperations.keptRecoveryKey(in: txn) }
    }
}
