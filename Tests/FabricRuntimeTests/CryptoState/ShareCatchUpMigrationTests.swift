import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 11 to 12, which adds `key_share_by_user` and the empty `share_catch_up` and makes
/// the sharing policy's code 4 (`allDevices`) storable; and what an older build does with a store this build moved to
/// version 12.
@Suite(.serialized, .scratchDirectory)
struct ShareCatchUpMigrationTests {
    /// The checked-in version 11 fixture (made by the build that took the store to 11), given a withheld share and an
    /// account choice, is migrated by the owner: both rows stay as they were, the catch-up table exists empty, a user's
    /// withheld shares are read through the new index, and the new choice's code is accepted.
    @Test func versionElevenGainsTheCatchUpAndKeepsItsShares() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .eleventh)
        let file = store.store.paths.store
        try RawFile.execute(
            """
            INSERT INTO key_share (session_id, user_nid, device_id, state, from_index, batch_id, withheld_code)
            VALUES ('c2Vzc2lvbg', 7, 'PHONE', 4, 3, NULL, 'm.unverified')
            """, on: file)
        try RawFile.execute("INSERT INTO sharing_policy_account (id, policy) VALUES (1, 2)", on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let marks = try RawFile.integer("SELECT count(*) FROM share_catch_up", on: file)
        let shares = try RawFile.integer("SELECT count(*) FROM key_share WHERE user_nid = 7 AND state = 4 AND from_index = 3", on: file)
        let index = try RawFile.integer("SELECT count(*) FROM sqlite_schema WHERE type = 'index' AND name = 'key_share_by_user'", on: file)
        try RawFile.execute("UPDATE sharing_policy_account SET policy = 4 WHERE id = 1", on: file)
        let policy = try RawFile.integer("SELECT policy FROM sharing_policy_account WHERE id = 1", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 12)
        #expect(marks == 0)
        #expect(shares == 1)
        #expect(index == 1)
        #expect(policy == 4)
    }

    /// A build whose `e2ee` module knows version 11 meets a store this build took to version 12: its owner refuses the store
    /// (`schemaTooNew(12)`), its readers open the store read-only at version 12, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionElevenRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .twelfth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionElevenE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.twelfth))
        #expect(opening == .readOnly(.twelfth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the catch-up declared it: version 11, with the steps to 11.
private enum VersionElevenE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 11.
    static let currentVersion = SchemaVersion.eleventh
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 11.
    static let steps = Array(E2EEModule.steps.prefix(10))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
