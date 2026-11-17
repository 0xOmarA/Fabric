import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 12 to 13, which adds `key_request.asks` and `key_request.asked_at` (the
/// ask-again pace's count and time, EI 1.22); and what an older build does with a store this build moved to version 13.
@Suite(.serialized, .scratchDirectory)
struct KeyRequestAsksMigrationTests {
    /// The checked-in version 12 fixture (made by the build that took the store to 12), given a sent request, is migrated by
    /// the owner: the request keeps its state and ID and reads 0 asks and no time, which the timer stamps at its first pass,
    /// and a request written after the upgrade stores both columns.
    @Test func versionTwelveRequestsReadNoAsksAndNoTime() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .twelfth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO key_request (session_id, request_id, room_nid, state, intent_id) VALUES ('c2Vzc2lvbg', 'req-1', 1, 2, NULL)", on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let kept = try RawFile.integer(
            "SELECT count(*) FROM key_request WHERE session_id = 'c2Vzc2lvbg' AND request_id = 'req-1' AND state = 2 AND asks = 0 AND asked_at IS NULL",
            on: file)
        try RawFile.execute("UPDATE key_request SET asks = 1, asked_at = 1793005200000 WHERE session_id = 'c2Vzc2lvbg'", on: file)
        let stored = try RawFile.integer("SELECT count(*) FROM key_request WHERE asks = 1 AND asked_at = 1793005200000", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 13)
        #expect(kept == 1)
        #expect(stored == 1)
    }

    /// A build whose `e2ee` module knows version 12 meets a store this build took to version 13: its owner refuses the store
    /// (`schemaTooNew(13)`), its readers open the store read-only at version 13, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionTwelveRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .thirteenth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionTwelveE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.thirteenth))
        #expect(opening == .readOnly(.thirteenth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the ask-again pace declared it: version 12, with the steps to 12.
private enum VersionTwelveE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 12.
    static let currentVersion = SchemaVersion.twelfth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 12.
    static let steps = Array(E2EEModule.steps.prefix(11))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
