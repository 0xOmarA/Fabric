import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The `e2ee` module's step from version 15 to 16, which adds `pending_bundle.file_form`: every row written before is
/// marked clear, and the file (with its key) of a bundle already imported or expired is discarded at once; the owner then
/// seals the clear files that remain (`PendingBundleStore.sealClearFiles`). And what an older build does with a store
/// this build moved to version 16.
@Suite(.serialized, .scratchDirectory)
struct SealedBundleFilesMigrationTests {
    /// The checked-in version 15 fixture (made by the build that took the store to 15), given a bundle still waiting for
    /// its join and one already imported, both with their key in clear, is migrated by the owner: the imported bundle's file
    /// is gone, the waiting one is marked clear and still opens; the owner's sealing pass then leaves no key on disk.
    @Test func versionFifteenDiscardsSettledKeysAndTheOwnerSealsTheRest() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .fifteenth)
        let file = store.store.paths.store
        let fileHex = HistoryBundleSealingTests.file.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        try RawFile.execute(
            "INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state) VALUES (9001, 9002, x'\(fileHex)', 1, 1), (9001, 9003, x'\(fileHex)', 1, 3)",
            on: file)

        // Act
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'e2ee'", on: file)
        let waitingClear = try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE inviter_nid = 9002 AND file_form = 1", on: file)
        let importedDiscarded = try RawFile.integer(
            "SELECT count(*) FROM pending_bundle WHERE inviter_nid = 9003 AND file_form = 3 AND length(file) = 0 AND state = 3", on: file)
        let sealed = try await CryptoStore.write(writer) { txn throws(StoreFailure) in try PendingBundleStore.sealClearFiles(in: &txn) }.value
        await writer.release()
        let keys = try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE instr(file, x'\(HistoryBundleSealingTests.keyHex)') > 0", on: file)
        let forms = try RawFile.integer("SELECT count(*) FROM pending_bundle WHERE inviter_nid = 9002 AND file_form = 2", on: file)

        // Assert
        #expect(version == E2EEModule.currentVersion.value)
        #expect(E2EEModule.currentVersion.value >= 16)
        #expect(waitingClear == 1)
        #expect(importedDiscarded == 1)
        #expect(sealed == 1)
        #expect(keys == 0)
        #expect(forms == 1)
    }

    /// A build whose `e2ee` module knows version 15 meets a store this build took to version 16: its owner refuses the store
    /// (`schemaTooNew(16)`), its readers open the store read-only at version 16, and the file keeps its exact bytes.
    @Test func aBuildThatKnowsVersionFifteenRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(E2EEModule.id, .sixteenth)
        let older = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, VersionFifteenE2EEModule.self])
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
        #expect(acquisition == .schemaTooNew(.sixteenth))
        #expect(opening == .readOnly(.sixteenth))
        #expect(after == before)
    }
}

/// The `e2ee` module as the build before sealed bundle files declared it: version 15, with the steps to 15.
private enum VersionFifteenE2EEModule: SchemaModule {
    /// `e2ee`.
    static let id = E2EEModule.id
    /// Version 15.
    static let currentVersion = SchemaVersion.fifteenth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = E2EEModule.creation
    /// The steps to version 15.
    static let steps = Array(E2EEModule.steps.prefix(14))
    /// As the module requires.
    static let requires = E2EEModule.requires
}
