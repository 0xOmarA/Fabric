import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 7 to 8, which gives `withheld_share` the first message index each device was
/// entitled to and why it did not get the key, and what an older build does with a store this build moved to version 8.
@Suite(.serialized, .scratchDirectory)
struct WithheldShareReasonsMigrationTests {
    /// The checked-in version 7 fixture, given a recorded device, is migrated by the owner through version 8 to the current version: the row is kept,
    /// with `from_index` 0 (it counts against every message of its session, as version 7 read it) and `reason` 0, the
    /// mark of a row recorded before reasons were kept, which the menu reads from its code and today's trust; and
    /// `readable_from` empty (the device got no key later).
    @Test func versionSevenRowsKeepTheirDeviceAndReadAsRecordedBeforeReasons() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .seventh)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code) VALUES ('c2Vzc2lvbg', 1, 'PHONE', 'm.unverified')", on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let kept = try RawFile.integer(
            "SELECT count(*) FROM withheld_share WHERE device_id = 'PHONE' AND from_index = 0 AND reason = \(KeyRefusalReason.recordedBeforeReasons.rawValue) AND readable_from IS NULL",
            on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 8)
        #expect(kept == 1)
    }

    /// A build whose `e2ee` module knows version 7 meets a store this build took to version 8: its owner refuses the store
    /// (`schemaTooNew(8)`), its readers open the store read-only at version 8, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionSevenRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .eighth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionSevenE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.eighth))
        #expect(opening == .readOnly(.eighth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the withheld shares' reasons declared it: version 7, with the steps to 7.
enum VersionSevenE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 7.
    static let currentVersion = SchemaVersion.seventh
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 7.
    static let steps = Array(E2EEModule.steps.prefix(6))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
