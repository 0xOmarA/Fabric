import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// `m.key_backup` from sync reaches the backup state in the batch transaction that stores it (spec "Server-side key
/// backups", `m.key_backup`; EI 1.27; the A49 repairs R170 and R202): a valid preference is recorded and asks for the
/// version to be read, one the spec says to ignore leaves the preference unset, and a composition without backup changes
/// nothing.
@Suite(.scratchDirectory)
struct KeyBackupPreferenceIngestTests {
    /// `{"enabled": false}` on a fresh store becomes the disabled preference and asks for one version read; the same
    /// content again (Fabric's own write echoed) changes nothing and asks for nothing more.
    @Test func aStatedPreferenceIsRecordedOnceAndAsksForTheVersion() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let ingest = Self.ingest(unit, keyBackup: .applied(BackupPreferences(creator: IntentCreator(kinds: unit.kinds))))
        let disabled = try KeyBackupUnit.keyBackupEvents([#"{"enabled":false}"#])

        // Act
        try await unit.write { txn throws(StoreFailure) in try ingest.applyAccountData(disabled, in: &txn) }
        let first = try await unit.state().preference
        let readsAfterFirst = try await unit.versionReads()
        try await unit.write { txn throws(StoreFailure) in try ingest.applyAccountData(disabled, in: &txn) }

        // Assert
        #expect(first == .disabled)
        #expect(readsAfterFirst == 1)
        #expect(try await unit.state().preference == .disabled)
        #expect(try await unit.versionReads() == 1)
    }

    /// A batch holding several `m.key_backup` events applies the last one, as DC stores it.
    @Test func theLastPreferenceOfABatchWins() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let ingest = Self.ingest(unit, keyBackup: .applied(BackupPreferences(creator: IntentCreator(kinds: unit.kinds))))
        let events = try KeyBackupUnit.keyBackupEvents([#"{"enabled":false}"#, #"{"enabled":true}"#])

        // Act
        try await unit.write { txn throws(StoreFailure) in try ingest.applyAccountData(events, in: &txn) }

        // Assert
        #expect(try await unit.state().preference == .enabled)
    }

    /// Content whose `enabled` is missing or not a boolean MUST be ignored: a fresh store keeps `unset` and asks for no
    /// read, and a store whose preference was disabled goes back to `unset`, as the configuration verdict reads the same
    /// document, so the two never disagree.
    @Test(arguments: [#"{"enabled":"yes"}"#, "{}", #"{"enabled":null}"#])
    func malformedKeyBackupPreferenceIsIgnored(_ content: String) async throws {
        // Arrange
        let fresh = try await KeyBackupUnit.make()
        let disabled = try await KeyBackupUnit.make()
        try await disabled.write { txn throws(StoreFailure) in try BackupStateStore.setPreference(.disabled, in: &txn) }
        let freshIngest = Self.ingest(fresh, keyBackup: .applied(BackupPreferences(creator: IntentCreator(kinds: fresh.kinds))))
        let disabledIngest = Self.ingest(disabled, keyBackup: .applied(BackupPreferences(creator: IntentCreator(kinds: disabled.kinds))))
        let events = try KeyBackupUnit.keyBackupEvents([content])

        // Act
        try await fresh.write { txn throws(StoreFailure) in try freshIngest.applyAccountData(events, in: &txn) }
        try await disabled.write { txn throws(StoreFailure) in try disabledIngest.applyAccountData(events, in: &txn) }

        // Assert
        #expect(try await fresh.state().preference == .unset)
        #expect(try await fresh.versionReads() == 0)
        #expect(try await disabled.state().preference == .unset)
    }

    /// A composition without backup (a guest owner's) stores the document elsewhere and leaves the backup state alone.
    @Test func anIngestWithoutBackupLeavesThePreferenceUnset() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let ingest = Self.ingest(unit, keyBackup: .ignored)
        let events = try KeyBackupUnit.keyBackupEvents([#"{"enabled":false}"#])

        // Act
        try await unit.write { txn throws(StoreFailure) in try ingest.applyAccountData(events, in: &txn) }

        // Assert
        #expect(try await unit.state().preference == .unset)
        #expect(try await unit.versionReads() == 0)
    }

    /// The ingest of `unit`'s device applying `m.key_backup` as `keyBackup` says.
    static func ingest(_ unit: KeyBackupUnit, keyBackup: KeyBackupPreferenceIngest) -> CryptoIngest {
        CryptoIngest(device: unit.own, creator: IntentCreator(kinds: unit.kinds), sources: .detached, consumers: [], keyBackup: keyBackup)
    }
}
