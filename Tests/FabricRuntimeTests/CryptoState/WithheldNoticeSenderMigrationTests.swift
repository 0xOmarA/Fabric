import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 7 to 8, which drops the withheld notices kept before (taken from whoever sent
/// them, mostly in clear) and rebuilds their table with `sender_nid`, and sends the messages they labelled back to waiting
/// for their key; and what an older build does with a store this build moved to version 8.
@Suite(.serialized, .scratchDirectory)
struct WithheldNoticeSenderMigrationTests {
    /// The checked-in version 7 fixture, given a notice in the old table and a message it labelled withheld, is migrated
    /// by the owner: the old notice is gone, the table takes a notice with its sender, the message waits for its key again
    /// (reason 1, no detail), and a message undecryptable for another reason keeps it.
    @Test func versionSevenDropsItsNoticesAndTheirLabels() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .seventh)
        let file = store.store.paths.store
        try RawFile.execute(
            "INSERT INTO withheld_notice (session_id, sender_curve, code, received_seq) VALUES ('c2Vzc2lvbg', x'01', 'm.unverified', 1)",
            on: file)
        try RawFile.execute(
            """
            INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
            VALUES (9001, 1, 'c2Vzc2lvbg', 1, 4, CAST('m.unverified' AS BLOB), 4, 1), (9002, 1, 'b3RoZXI', 1, 2, NULL, 4, 1)
            """, on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let notices = try RawFile.integer("SELECT count(*) FROM withheld_notice", on: file)
        try RawFile.execute(
            "INSERT INTO withheld_notice (session_id, sender_curve, sender_nid, code, received_seq) VALUES ('c2Vzc2lvbg', x'01', 1, 'm.unverified', 2)",
            on: file)
        let relabelled = try RawFile.integer("SELECT count(*) FROM undecryptable WHERE event_nid = 9001 AND reason = 1 AND reason_detail IS NULL", on: file)
        let other = try RawFile.integer("SELECT reason FROM undecryptable WHERE event_nid = 9002", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 8)
        #expect(notices == 0)
        #expect(try RawFile.integer("SELECT count(*) FROM withheld_notice WHERE sender_nid = 1", on: file) == 1)
        #expect(relabelled == 1)
        #expect(other == 2)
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

/// The `e2ee` module as the build before the withheld notices' sender declared it: version 7, with the steps to 7.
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
