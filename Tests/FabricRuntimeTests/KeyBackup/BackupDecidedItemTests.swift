import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// EI 1.12's `backupDecided` item (the A49 repair R170): done once backup is trusted and enabled or the user turned it off
/// through `m.key_backup`; with `m.key_backup.enabled` true and the key at hand it turns backup on without asking; otherwise
/// it waits for the user.
@Suite(.scratchDirectory)
struct BackupDecidedItemTests {
    /// `m.key_backup.enabled: false` is the user's decision wherever it was made: the item is done at once, whatever the
    /// server's version.
    @Test func aDisabledPreferenceSettlesTheItem() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let driver = BackupDecidedDriver(own: unit.own)
        try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.disabled, in: &txn) }

        // Act
        let standing = try await unit.write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers([driver]), in: &txn) }

        // Assert
        #expect(standing[.backupDecided] == .done)
        #expect(try await unit.backupDecided() == .done)
    }

    /// A known version whose trust lets this device upload (signed by the master key) is backup on: the item is done.
    @Test func aTrustedVersionSettlesTheItem() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let driver = BackupDecidedDriver(own: unit.own)
        try await unit.read(version: "1", of: try BackupPrivateKey.generate(), trust: .signedByMaster)

        // Act
        let standing = try await unit.write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers([driver]), in: &txn) }

        // Assert
        #expect(standing[.backupDecided] == .done)
    }

    /// `m.key_backup.enabled: true`, a version read as untrusted, and the key that opens it held (it arrived after the
    /// read): the first evaluation turns backup on by evaluating the version's trust again with the held key, without
    /// asking; the next evaluation finds backup on and settles the item.
    @Test func anEnabledPreferenceWithTheHeldKeyTurnsBackupOnByItself() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let driver = BackupDecidedDriver(own: unit.own)
        let key = try BackupPrivateKey.generate()
        try await unit.read(version: "1", of: key, trust: .untrusted)
        try await unit.hold(key, source: .secretShare)
        try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.enabled, in: &txn) }

        // Act
        let first = try await unit.write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers([driver]), in: &txn) }
        let trust = try await unit.state().trust
        let second = try await unit.write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers([driver]), in: &txn) }

        // Assert
        #expect(first[.backupDecided] == .awaitingUser)
        #expect(trust == .keyMatchesTrustedKey)
        #expect(second[.backupDecided] == .done)
    }

    /// Without the key, or without `m.key_backup` asking for backup, nothing turns backup on: the item waits for the user
    /// and the stored trust stays as it was read.
    @Test(arguments: [UndecidedBackup.enabledWithoutKey, .keyWithoutPreference, .neverRead])
    func withoutKeyOrPreferenceTheItemWaitsForTheUser(_ setup: UndecidedBackup) async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let driver = BackupDecidedDriver(own: unit.own)
        let key = try BackupPrivateKey.generate()
        if setup != .neverRead {
            try await unit.read(version: "1", of: key, trust: .untrusted)
        }
        if setup == .keyWithoutPreference {
            try await unit.hold(key, source: .secretShare)
        }
        if setup != .keyWithoutPreference {
            try await unit.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.enabled, in: &txn) }
        }

        // Act
        let standing = try await unit.write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers([driver]), in: &txn) }
        let trust = try await unit.state().trust

        // Assert
        #expect(standing[.backupDecided] == .awaitingUser)
        #expect(trust == (setup == .neverRead ? .notApplicable : .untrusted))
        #expect(try await unit.backupDecided() == .pending)
    }

    /// The loop that evaluates the item again writes only for a decision that moves it: backup on, turned off, or one it
    /// can turn on by itself.
    @Test func theLoopEvaluatesOnlyADecisionThatMovesTheItem() throws {
        // Arrange
        let version = try KeyBackupUnit.version("1", of: try BackupPrivateKey.generate())
        let decisions: [BackupDecision] = [.declined, .enabled, .keyObtainable(version), .undecided]

        // Act
        let moves = decisions.map(BackupDecisionLoop.moves)

        // Assert
        #expect(moves == [true, true, true, false])
    }
}

/// A backup state in which nothing turns backup on.
enum UndecidedBackup: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// `m.key_backup.enabled: true`, an untrusted version, no key held.
    case enabledWithoutKey
    /// The key that opens the untrusted version is held, but `m.key_backup` was never set.
    case keyWithoutPreference
    /// `m.key_backup.enabled: true`, but the version was never read.
    case neverRead

    /// The case name.
    var testDescription: String { rawValue }
}
