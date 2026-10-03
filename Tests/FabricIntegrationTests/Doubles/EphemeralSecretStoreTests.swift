import FabricCore
import FabricStore
import FabricTestDoubles
import Testing

/// `EphemeralSecretStore`: the three answers of a secret store are never collapsed (backbone 5.3, C29).
struct EphemeralSecretStoreTests {
    /// An item that was written reads back as present with its length, an item never written as absent.
    @Test func readDistinguishesPresentFromAbsent() throws {
        // Arrange
        let store = EphemeralSecretStore()
        let item = try SecretItemName("access-token")
        let missing = try SecretItemName("refresh-token")
        try store.write(SecretBytes([1, 2, 3, 4, 5]), to: item)

        // Act
        let present = store.read(item)
        let absent = store.read(missing)

        // Assert
        guard case .present(let secret) = present else {
            Issue.record("expected a present secret, got \(present)")
            return
        }
        #expect(secret.count == 5)
        guard case .absent = absent else {
            Issue.record("expected an absent secret, got \(absent)")
            return
        }
    }

    /// A store switched to unavailable answers every read as unavailable with the reason, even for items it
    /// holds, and answers normally again when switched back.
    @Test func unavailableStoreNeverAnswersAbsentOrPresent() throws {
        // Arrange
        let store = EphemeralSecretStore()
        let item = try SecretItemName("access-token")
        try store.write(SecretBytes([9]), to: item)

        // Act
        store.setAnswering(.unavailable(.locked))
        let whileLocked = store.read(item)
        let missingWhileLocked = store.read(try SecretItemName("other"))
        store.setAnswering(.answering)
        let afterUnlock = store.read(item)

        // Assert
        guard case .unavailable(.locked) = whileLocked, case .unavailable(.locked) = missingWhileLocked else {
            Issue.record("expected unavailable(locked) twice, got \(whileLocked) and \(missingWhileLocked)")
            return
        }
        guard case .present(let secret) = afterUnlock else {
            Issue.record("expected the item back after unlocking, got \(afterUnlock)")
            return
        }
        #expect(secret.count == 1)
    }

    /// Writes and deletes fail while the store is unavailable and change nothing.
    @Test func unavailableStoreRefusesWritesAndKeepsItsItems() throws {
        // Arrange
        let store = EphemeralSecretStore()
        let item = try SecretItemName("access-token")
        try store.write(SecretBytes([7, 7]), to: item)
        store.setAnswering(.unavailable(.interactionRequired))

        // Act
        let writeFailure = #expect(throws: EphemeralSecretStoreError.self) {
            try store.write(SecretBytes([8]), to: item)
        }
        let deleteFailure = #expect(throws: EphemeralSecretStoreError.self) {
            try store.delete(item)
        }
        store.setAnswering(.answering)
        let afterwards = store.read(item)

        // Assert
        #expect(writeFailure == .unavailable(.interactionRequired))
        #expect(deleteFailure == .unavailable(.interactionRequired))
        guard case .present(let secret) = afterwards else {
            Issue.record("expected the original item, got \(afterwards)")
            return
        }
        #expect(secret.count == 2)
    }

    /// An empty item name is refused.
    @Test func emptyItemNameIsRefused() {
        // Arrange
        let name = ""

        // Act
        let failure = #expect(throws: SecretItemNameError.self) {
            try SecretItemName(name)
        }

        // Assert
        #expect(failure == .empty)
    }

    /// The sealing-key provider follows the store: a provisioned key is available, a locked store makes it
    /// unavailable with the store's reason, and a deleted key is reported as unavailable, never as a key of
    /// zeros.
    @Test func sealingKeyProviderFollowsTheStore() throws {
        // Arrange
        let store = EphemeralSecretStore()
        let keys = store.sealingKeyProvider(for: .sealingKey)
        let beforeProvisioning = keys.currentSealingKey()
        try store.provisionSealingKey(.sealingKey, seed: 11)

        // Act
        let provisioned = keys.currentSealingKey()
        store.setAnswering(.unavailable(.locked))
        let locked = keys.currentSealingKey()
        store.setAnswering(.answering)
        try store.delete(.sealingKey)
        let deleted = keys.currentSealingKey()

        // Assert
        guard case .unavailable(.denied) = beforeProvisioning else {
            Issue.record("expected unavailable(denied) before provisioning, got \(beforeProvisioning)")
            return
        }
        guard case .available = provisioned else {
            Issue.record("expected an available key, got \(provisioned)")
            return
        }
        guard case .unavailable(.locked) = locked else {
            Issue.record("expected unavailable(locked), got \(locked)")
            return
        }
        guard case .unavailable(.denied) = deleted else {
            Issue.record("expected unavailable(denied) after deletion, got \(deleted)")
            return
        }
    }

    /// A key that is not 32 bytes cannot be a sealing key, so the provider reports it unavailable.
    @Test func wronglySizedSealingKeyIsUnavailable() throws {
        // Arrange
        let store = EphemeralSecretStore()
        try store.write(SecretBytes(Array(repeating: 1, count: 16)), to: .sealingKey)

        // Act
        let read = store.sealingKeyProvider(for: .sealingKey).currentSealingKey()

        // Assert
        guard case .unavailable(.denied) = read else {
            Issue.record("expected unavailable(denied), got \(read)")
            return
        }
    }
}
