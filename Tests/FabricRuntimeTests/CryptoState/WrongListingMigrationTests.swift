import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 13 to 14, which adds the empty `wrong_listing` and makes `withheld_share.reason`
/// code 7 (`listedWrongly`) storable; and what an older build does with a store this build moved to version 14.
@Suite(.serialized, .scratchDirectory)
struct WrongListingMigrationTests {
    /// The checked-in version 13 fixture (made by the build that took the store to 13), given a withheld share, is
    /// migrated by the owner: the share stays as it was, the wrongly listed devices' table exists empty and takes a row,
    /// and a withheld share with the new reason is stored.
    @Test func versionThirteenGainsTheWrongListingsAndKeepsItsShares() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .thirteenth)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code, from_index, reason)
            VALUES ('c2Vzc2lvbg', 7, 'PHONE', 'm.unverified', 3, 1)
            """, on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let listings = try RawFile.integer("SELECT count(*) FROM wrong_listing", on: file)
        let kept = try RawFile.integer("SELECT count(*) FROM withheld_share WHERE user_nid = 7 AND reason = 1 AND from_index = 3", on: file)
        try RawFile.execute("INSERT INTO wrong_listing (user_nid, device_id, reason) VALUES (7, 'ODD', 2)", on: file)
        try RawFile.execute(
            """
            INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code, from_index, reason)
            VALUES ('c2Vzc2lvbg', 7, 'ODD', 'm.unverified', 3, 7)
            """, on: file)
        let listed = try RawFile.integer("SELECT count(*) FROM wrong_listing WHERE user_nid = 7 AND device_id = 'ODD' AND reason = 2", on: file)
        let recorded = try RawFile.integer("SELECT count(*) FROM withheld_share WHERE device_id = 'ODD' AND reason = 7", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 14)
        #expect(listings == 0)
        #expect(kept == 1)
        #expect(listed == 1)
        #expect(recorded == 1)
    }

    /// A build whose `e2ee` module knows version 13 meets a store this build took to version 14: its owner refuses the store
    /// (`schemaTooNew(14)`), its readers open the store read-only at version 14, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionThirteenRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fourteenth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionThirteenE2EEModule.self])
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

/// The `e2ee` module as the build before the wrongly listed devices declared it: version 13, with the steps to 13.
private enum VersionThirteenE2EEModule: SchemaModule {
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
