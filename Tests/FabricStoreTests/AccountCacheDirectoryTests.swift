import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The account's cache directory `<caches>/<AccountKey>/` (backbone 3.1): the owner makes it at every acquisition, under
/// its lease, when it is missing, and nothing else makes it. An acquisition that finds the account directory retired by
/// the logout wipe fails before it, so the wipe's deletion of the cache directory is final.
@Suite(.scratchDirectory)
struct AccountCacheDirectoryTests {
    /// The store's creation makes no cache directory; the first acquisition makes it, and an acquisition after the caches
    /// were emptied (by the user or the system) makes it again, without touching what the media cache keeps inside.
    @Test func everyAcquisitionMakesItsAccountsMissingCacheDirectory() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let cacheDirectory = fixture.store.paths.cacheDirectory
        let beforeAcquisition = FilePresence.of(cacheDirectory)

        // Act
        _ = try await fixture.acquirer().acquire(fixture.store, as: .app, wait: .immediate)
        let afterFirst = FilePresence.of(cacheDirectory)
        try FileManager.default.createDirectory(at: fixture.store.paths.mediaCache, withIntermediateDirectories: false)
        _ = try await fixture.acquirer().acquire(fixture.store, as: .host, wait: .immediate)
        let mediaKept = FilePresence.of(fixture.store.paths.mediaCache)
        try FileManager.default.removeItem(at: fixture.root.cachesRoot)
        _ = try await fixture.acquirer().acquire(fixture.store, as: .app, wait: .immediate)
        let afterEmptied = FilePresence.of(cacheDirectory)

        // Assert
        #expect(beforeAcquisition == .absent)
        #expect(afterFirst == .present)
        #expect(mediaKept == .present)
        #expect(afterEmptied == .present)
        #expect(FilePresence.of(fixture.store.paths.mediaCache) == .absent)
    }

    /// An acquisition after the logout wipe moved the account directory away fails `accountDirectoryMissing` and makes
    /// no cache directory, whichever role asks.
    @Test(arguments: [ProcessRole.app, .agent, .host])
    func anAcquisitionAfterTheWipeRetiredTheDirectoryMakesNoCacheDirectory(role: ProcessRole) async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let tombstone = fixture.root.accounts.appending(path: ".wipe-" + fixture.account.rawValue, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.store.paths.directory, to: tombstone)

        // Act
        let failure = await #expect(throws: OwnershipFailure.self) {
            _ = try await fixture.acquirer().acquire(fixture.store, as: role, wait: .immediate)
        }

        // Assert
        #expect(failure == .accountDirectoryMissing)
        #expect(FilePresence.of(fixture.store.paths.cacheDirectory) == .absent)
        #expect(FilePresence.of(fixture.root.cachesRoot) == .absent)
    }
}
