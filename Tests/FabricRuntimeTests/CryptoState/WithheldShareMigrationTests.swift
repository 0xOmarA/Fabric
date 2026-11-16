import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 6 to 7, which adds `withheld_share` (every device an outbound session's key was
/// withheld from, kept after rotation, which a sent message's menu reads), and what an older build does with a store this
/// build moved to version 7.
@Suite(.serialized, .scratchDirectory)
struct WithheldShareMigrationTests {
    /// The checked-in version 6 fixture, given a withheld share of its outbound session, is migrated by the owner through
    /// version 7 to the current version: the record's table exists and is empty (a message sent before the upgrade names no one), and the share
    /// row is kept as it was.
    @Test func versionSixGainsAnEmptyRecordAndKeepsItsShares() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .sixth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO key_share (session_id, user_nid, device_id, state, from_index, batch_id, withheld_code) VALUES ('c2Vzc2lvbg', 1, 'PHONE', 4, 0, NULL, 'm.unverified')",
            on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let records = try RawFile.integer("SELECT count(*) FROM withheld_share", on: file)
        let shares = try RawFile.integer("SELECT count(*) FROM key_share WHERE session_id = 'c2Vzc2lvbg' AND state = 4", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 7)
        #expect(records == 0)
        #expect(shares == 1)
    }

    /// A build whose `e2ee` module knows version 6 meets a store this build took to version 7: its owner refuses the store
    /// (`schemaTooNew(7)`, which the app shows as storage it may only read and waits for a newer build), its readers open
    /// the store read-only at version 7, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionSixRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .seventh)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionSixE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.seventh))
        #expect(opening == .readOnly(.seventh))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the withheld shares' record declared it: version 6, with the steps to 6.
enum VersionSixE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 6.
    static let currentVersion = SchemaVersion.sixth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 6.
    static let steps = Array(E2EEModule.steps.prefix(5))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
