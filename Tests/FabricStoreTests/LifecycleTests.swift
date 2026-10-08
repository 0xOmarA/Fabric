import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Account store creation and lifecycle (backbone 2.6, 3.8; DC 22, row 22.5).
@Suite(.scratchDirectory)
struct LifecycleTests {
    /// A new account store is built under its `.creating` name and renamed into place at generation 0 and commit 0,
    /// awaiting its first sync, with a 16-byte store ID, no `.creating` leftover and `accounts/` excluded from backup
    /// (backbone 2.6, 3.1).
    @Test func newStoreIsRenamedIntoPlaceAwaitingItsFirstSync() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")

        // Act
        let fixture = try StoreFixture(rootURL: root)
        let meta = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.storeMeta() }

        // Assert
        #expect(meta.value.lifecycle == .awaitingFirstSync)
        #expect(meta.value.commitSeq == (try CommitSeq(0)))
        #expect(meta.value.storeID.bytes.count == 16)
        #expect(meta.version.generation == (try OwnershipGeneration(0)))
        #expect(try FileBytes.names(in: fixture.store.paths.directory).filter { $0.contains("creating") } == [])
        #expect(try URL(filePath: fixture.root.accounts.path()).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    /// A store created with the identity login chose before it existed (the sealing item names it first, C29) carries
    /// exactly that store ID (CR-W12-2).
    @Test func storeCreatedWithAChosenIdentityCarriesIt() async throws {
        // Arrange
        let fixture = try StoreFixture(rootURL: try TestScratch.newFolder(named: "store"), creation: .useExisting)
        let chosen = try StoreID(bytes: Array(1...16))

        // Act
        try AccountStoreFile.create(fixture.store, identity: chosen, modules: fixture.modules, creator: .app)
        let meta = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.storeMeta() }

        // Assert
        #expect(meta.value.storeID == chosen)
        #expect(meta.value.lifecycle == .awaitingFirstSync)
    }

    /// Creating a store where one already exists is refused as a `storeInvariant` constraint, so a login can never
    /// replace an existing store.
    @Test func creatingASecondStoreForTheSameAccountIsRefused() throws {
        // Arrange
        let fixture = try StoreFixture.fresh()

        // Act
        let failure = #expect(throws: StoreFailure.self) {
            _ = try AccountStoreFile.create(fixture.store, modules: fixture.modules, creator: .app)
        }

        // Assert
        #expect(failure == .constraint(ConstraintName(kind: .storeInvariant, detail: "an account store already exists")))
    }

    /// A `.creating` file left by an interrupted creation is removed and the store is created afresh.
    @Test func leftoverOfAnInterruptedCreationIsReplaced() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        let paths = FabricPaths(root: root).account(try AccountKey("0123456789abcdef0123456789abcdef"))
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        try Data("half a store".utf8).write(to: paths.creatingStore)

        // Act
        let fixture = try StoreFixture(rootURL: root)

        // Assert
        #expect(FileManager.default.fileExists(atPath: fixture.store.paths.creatingStore.path()) == false)
        #expect(FileManager.default.fileExists(atPath: fixture.store.paths.store.path()))
    }

    /// Marking the store initialized, as the skeleton's final segment does, is visible to later readers and marks no
    /// input kind.
    @Test func skeletonFinalSegmentMarksTheStoreInitialized() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()

        // Act
        let record = try await writer.write(.ownership, context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            return try txn.storeMeta().lifecycle
        }

        // Assert
        #expect(record.value == .initialized)
        #expect(record.record.changes.isEmpty)
        #expect(try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.storeMeta().lifecycle }.value == .initialized)
    }
}
