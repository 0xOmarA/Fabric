import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 16 to 17, which adds `incoming_request.answer_batch` (an answer to another own
/// device's request counts as given only once it left, the audit's S-5): the checked-in version 16 fixture, given an open
/// and an answered request, migrates with both kept as they were and no answer on its way. And what an older build does
/// with a store this build moved to version 17.
@Suite(.serialized, .scratchDirectory)
struct IncomingAnswersMigrationTests {
    /// The version 16 fixture (made by the build that took the store to 16), given an open and an answered request, is
    /// migrated by the owner: both keep their state, neither has an answer on its way, and the version is 17.
    @Test func versionSixteenKeepsEveryRequestAsItWas() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .sixteenth)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO incoming_request (requester, request_id, kind, subject, state) VALUES ('PHONE', 'r1', 1, x'73', 1), ('PHONE', 'r2', 1, x'73', 2)",
            on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let open = try RawFile.integer("SELECT count(*) FROM incoming_request WHERE request_id = 'r1' AND state = 1 AND answer_batch IS NULL", on: file)
        let answered = try RawFile.integer("SELECT count(*) FROM incoming_request WHERE request_id = 'r2' AND state = 2 AND answer_batch IS NULL", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 17)
        #expect(open == 1)
        #expect(answered == 1)
    }

    /// A build whose `e2ee` module knows version 16 meets a store this build took to version 17: its owner refuses the store
    /// (`schemaTooNew(17)`), its readers open the store read-only at version 17, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionSixteenRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .seventeenth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionSixteenE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.seventeenth))
        #expect(opening == .readOnly(.seventeenth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before answers on their way declared it: version 16, with the steps to 16.
private enum VersionSixteenE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 16.
    static let currentVersion = SchemaVersion.sixteenth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 16.
    static let steps = Array(E2EEModule.steps.prefix(15))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
