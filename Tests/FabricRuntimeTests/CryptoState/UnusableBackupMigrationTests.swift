import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 13 to 14, which changes no table and makes `backup_state.read_state` 4
/// (`unusable`, the audit's Y-1) storable; and what an older build does with a store this build moved to version 14.
@Suite(.serialized, .scratchDirectory)
struct UnusableBackupMigrationTests {
    /// The checked-in version 13 fixture, given a known backup version, is migrated by the owner: the row stays as it was,
    /// and a row naming an unusable version (its version kept, no auth data) is then stored and read back as unusable.
    @Test func versionThirteenKeepsItsBackupStateAndTakesAnUnusableVersion() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .thirteenth)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT OR REPLACE INTO backup_state (id, version, read_state, auth_data, trust, generation, preference)
            VALUES (1, '7', 2, CAST('{"public_key":"AAAA"}' AS BLOB), 4, 3, 2)
            """, on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let kept = try RawFile.integer(
            "SELECT count(*) FROM backup_state WHERE version = '7' AND read_state = 2 AND trust = 4 AND generation = 3 AND preference = 2", on: file)
        try RawFile.execute("UPDATE backup_state SET version = '8', read_state = 4, auth_data = NULL, trust = 5, generation = 4 WHERE id = 1", on: file)
        let unusable = try RawFile.integer("SELECT count(*) FROM backup_state WHERE version = '8' AND read_state = 4 AND auth_data IS NULL", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 14)
        #expect(kept == 1)
        #expect(unusable == 1)
    }

    /// A build whose `e2ee` module knows version 13 meets a store this build took to version 14: its owner refuses the store
    /// (`schemaTooNew(14)`), its readers open the store read-only at version 14, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionThirteenRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fourteenth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, BeforeUnusableE2EEModule.self])
        let before = try RawFile.digest(store.store.paths.store)

        // Act
        let acquisition: OwnershipFailure?
        do {
            _ = try await FileLeaseAcquirer(modules: older).acquire(store.store, as: .app, wait: .immediate)
            acquisition = nil
        } catch {
            acquisition = error
        }
        let opening = OpeningSummary(
            try StoreOpening.openReaders(store.store, modules: older, connections: try ReaderCount(1), profile: .host, sealing: store.keys))
        let after = try RawFile.digest(store.store.paths.store)

        // Assert
        #expect(acquisition == .schemaTooNew(.fourteenth))
        #expect(opening == .readOnly(.fourteenth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the unusable read state declared it: version 13, with the steps to 13.
private enum BeforeUnusableE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 13.
    static let currentVersion = SchemaVersion.thirteenth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 13.
    static let steps = Array(E2EEModule.steps.prefix(12))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
