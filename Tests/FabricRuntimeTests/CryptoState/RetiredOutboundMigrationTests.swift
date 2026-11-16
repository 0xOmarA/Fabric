import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 9 to 10, which adds `retired_outbound` (a replaced outbound session some device is
/// still owed, the audit's A-1), and what an older build does with a store this build moved to version 10.
@Suite(.serialized, .scratchDirectory)
struct RetiredOutboundMigrationTests {
    /// The checked-in version 9 fixture (made by the build that took the store to 9) is migrated by the owner through version 10 to the current version: the retired sessions' table exists and is
    /// empty (a session replaced before the upgrade had its owed rows deleted), and the fixture's outbound session stays.
    @Test func versionNineGainsAnEmptyRetiredTableAndKeepsItsSession() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .ninth)
        let file = store.store.paths.store
        let sessionsBefore = try RawFile.integer("SELECT count(*) FROM outbound_megolm", on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let retired = try RawFile.integer("SELECT count(*) FROM retired_outbound", on: file)
        let sessionsAfter = try RawFile.integer("SELECT count(*) FROM outbound_megolm", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 10)
        #expect(retired == 0)
        #expect(sessionsAfter == sessionsBefore)
    }

    /// A build whose `e2ee` module knows version 9 meets a store this build took to version 10: its owner refuses the
    /// store (`schemaTooNew(10)`), its readers open the store read-only at version 10, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionNineRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .tenth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionNineE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.tenth))
        #expect(opening == .readOnly(.tenth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before the retired sessions declared it: version 9, with the steps to 9.
enum VersionNineE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 9.
    static let currentVersion = SchemaVersion.ninth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 9.
    static let steps = Array(E2EEModule.steps.prefix(8))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
