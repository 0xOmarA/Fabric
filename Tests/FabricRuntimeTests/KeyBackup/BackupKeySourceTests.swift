import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Testing

/// Manual entry of a backup private key, and verification's independence from version discovery.
@Suite(.scratchDirectory)
struct BackupKeySourceTests {
    /// A backup made by another client without secret storage: the user types its decryption key. It is held as entered
    /// by the user, the version becomes `keyMatchesTrustedKey`, and its restore starts; nothing is written to secret
    /// storage.
    @Test func backupKeyEnteredAsRecoveryRestoresAndTrustsTheBackup() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let key = try BackupPrivateKey.generate()
        try await unit.read(version: "3", of: key, trust: .untrusted)
        let typed = RecoveryKeyCodec.encode(key.key.secret)
        let own = unit.own

        // Act
        let outcome = try await unit.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(typed, own: own, in: &txn) }
        let seeded = try await unit.write { txn throws(StoreFailure) in try RestoreProgressStore.isSeeded(try Self.version("3"), in: txn) }

        // Assert
        #expect(outcome == .adopted)
        #expect(try await unit.heldBackupKeySource() == .userEntry)
        #expect(try await unit.state().trust == .keyMatchesTrustedKey)
        #expect(seeded)
    }

    /// A key that opens another version, text that is no key at all, or a key while no version is known is refused, and
    /// nothing is held or restored.
    @Test func wrongBackupKeyIsRefused() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let unknown = try await KeyBackupUnit.make()
        try await unit.read(version: "3", of: try BackupPrivateKey.generate(), trust: .untrusted)
        let other = RecoveryKeyCodec.encode(try BackupPrivateKey.generate().key.secret)
        let own = unit.own
        let unknownOwn = unknown.own

        // Act
        let wrong = try await unit.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(other, own: own, in: &txn) }
        let garbled = try await unit.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(RecoveryKeyText("EsTc not a key"), own: own, in: &txn) }
        let early = try await unknown.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(other, own: unknownOwn, in: &txn) }
        let seeded = try await unit.write { txn throws(StoreFailure) in try RestoreProgressStore.isSeeded(try Self.version("3"), in: txn) }

        // Assert
        #expect(wrong == .doesNotOpenVersion)
        #expect(garbled == .notABackupKey)
        #expect(early == .noKnownVersion)
        #expect(try await unit.heldBackupKeySource() == nil)
        #expect(try await unknown.heldBackupKeySource() == nil)
        #expect(try await unit.state().trust == .untrusted)
        #expect(!seeded)
    }

    /// Before any backup version was read, verification only asks for the three cross-signing keys.
    @Test func verificationRequestsOnlyCrossSigningBeforeTheVersionRead() async throws {
        // Arrange
        let device = try await SelfVerifyingDevice.make()

        // Act
        _ = try await device.verifyByScanningTheTrustedDevicesCode()
        let requests = try await device.secretRequestsToTheTrustedDevice()

        // Assert
        #expect(Set(requests.keys) == ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"])
    }

    /// Backup version `name`.
    static func version(_ name: String) throws(StoreFailure) -> BackupVersion {
        do {
            return try BackupVersion(name)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "version"))
        }
    }
}
