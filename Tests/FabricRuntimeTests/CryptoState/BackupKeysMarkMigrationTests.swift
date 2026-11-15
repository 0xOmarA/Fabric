import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 5 to 6, which adds `backup_keys_mark` (the etag and count of the backup's keys
/// as the last version read saw them, which the retry of the on-demand fetch compares), and what an older build does
/// with a store this build moved to version 6.
@Suite(.serialized, .scratchDirectory)
struct BackupKeysMarkMigrationTests {
    /// The checked-in version 5 fixture, given a session a fetch already asked for, is migrated by the owner through
    /// version 6 to the current version: the mark's table exists and is empty (the next version read fills it, and a first mark is never taken for a
    /// change), and the asked row is kept, so the retry timer asks for that session again at its first lease.
    @Test func versionFiveGainsAnEmptyMarkAndKeepsTheAskedSessions() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fifth)
        let file = store.store.paths.store
        try RawFile.execute("INSERT INTO backup_fetch_asked (session_id, version) VALUES ('c2Vzc2lvbg', '7')", on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let marks = try RawFile.integer("SELECT count(*) FROM backup_keys_mark", on: file)
        let asked = try RawFile.integer("SELECT count(*) FROM backup_fetch_asked WHERE session_id = 'c2Vzc2lvbg'", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 6)
        #expect(marks == 0)
        #expect(asked == 1)
    }

    /// A build whose `e2ee` module knows version 5 meets a store this build took to version 6: its owner refuses the store
    /// (`schemaTooNew(6)`, which the app shows as storage it may only read and waits for a newer build), its readers open
    /// the store read-only at version 6, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionFiveRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .sixth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionFiveE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.sixth))
        #expect(opening == .readOnly(.sixth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the backup keys' mark declared it: version 5, with the steps to 5.
enum VersionFiveE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 5.
    static let currentVersion = SchemaVersion.fifth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 5.
    static let steps = Array(E2EEModule.steps.prefix(4))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
