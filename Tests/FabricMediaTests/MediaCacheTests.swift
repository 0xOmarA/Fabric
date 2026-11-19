import FabricAPI
import FabricCore
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The disk cache with its SQLite index and the decoded-image cache (ES 1.5.3).
@Suite(.scratchDirectory) struct MediaCacheTests {
    /// A pool over budget evicts least recently used files down to 80% of its budget, keeps the file just
    /// committed and the file read most recently (its batched access is written before eviction), and
    /// leaves other pools alone.
    @Test func poolOverItsCapEvictsLeastRecentlyUsedToEightyPercent() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"), budgets: CacheBudgets([.thumbnails: 1_000]))
        let keys = try (0..<5).map { try MediaResourceKey(source: .plain(try RepositoryHarness.uri("t\($0)")), variant: .senderThumbnail) }
        let avatar = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("a")), variant: .serverThumbnail(.crop32, .still))
        try await cache.prepareDirectory()
        for key in keys.prefix(4) {
            try Data(count: 240).write(to: cache.file(for: key.digest))
            _ = try await cache.commit(key.digest, pool: .thumbnails, content: .plainBytes)
        }
        try Data(count: 500).write(to: cache.file(for: avatar.digest))
        _ = try await cache.commit(avatar.digest, pool: .avatars, content: .plainBytes)
        _ = try await cache.lookup(keys[0].digest)

        // Act
        try Data(count: 240).write(to: cache.file(for: keys[4].digest))
        _ = try await cache.commit(keys[4].digest, pool: .thumbnails, content: .plainBytes)
        var survivors: [Int] = []
        for (index, key) in keys.enumerated() where try await cache.lookup(key.digest) != nil {
            survivors.append(index)
        }

        // Assert
        #expect(survivors == [0, 3, 4])
        #expect(try await cache.bytes(in: .thumbnails) == 720)
        #expect(try await cache.bytes(in: .avatars) == 500)
    }

    /// The launch sweep deletes files without rows and rows without files, so a kill between installing and
    /// indexing, or a file deleted behind the cache's back, leaves a consistent cache.
    @Test func launchSweepRemovesOrphanFilesAndRows() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let indexed = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("indexed")), variant: .original)
        let unindexed = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("unindexed")), variant: .original)
        let vanished = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("vanished")), variant: .original)
        try await cache.prepareDirectory()
        for key in [indexed, vanished] {
            try Data("x".utf8).write(to: cache.file(for: key.digest))
            _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)
        }
        try Data("orphan".utf8).write(to: cache.file(for: unindexed.digest))
        try FileManager.default.removeItem(at: cache.file(for: vanished.digest))

        // Act
        let report = try await cache.sweep()

        // Assert
        #expect(report == SweepReport(orphanFiles: 1, orphanRows: 1, partialFiles: 0))
        #expect(!FileManager.default.fileExists(atPath: cache.file(for: unindexed.digest).path(percentEncoded: false)))
        #expect(try await cache.lookup(indexed.digest)?.bytes == 1)
        #expect(try await cache.bytes(in: .originals) == 1)
    }

    /// An index file SQLite finds damaged (its header overwritten, as a power cut during a checkpoint can leave it) is
    /// started empty: a lookup is a miss, not a failure, and a commit and Clear Media Cache work. Before, every lookup, commit and clear failed with a storage error for as long as the file stayed.
    @Test
    func aDamagedIndexIsStartedEmptyAndTheCacheWorksAgain() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("damaged")), variant: .original)
        try await cache.prepareDirectory()
        try Data(repeating: 0xA5, count: 8_192).write(to: cache.indexURL)

        // Act
        let missed = try await cache.lookup(key.digest)
        try Data("x".utf8).write(to: cache.file(for: key.digest))
        _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)
        let found = try await cache.lookup(key.digest)?.bytes
        try await cache.clear(DestructiveConsent(confirming: .mediaCache))
        let afterClear = try await cache.lookup(key.digest)

        // Assert
        #expect(missed == nil)
        #expect(found == 1)
        #expect(afterClear == nil)
    }

    /// A cached file whose bytes were lost (a download installed without a flush and a power cut: the file is there,
    /// shorter than its row says) is a miss: its row and file are deleted, so the media is fetched again. Before, the
    /// lookup handed out the short file, a picture failed to decode on every try, and Try Again decoded the same bytes.
    @Test
    func aCachedFileShorterThanItsRowIsAMissAndIsDeleted() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("short")), variant: .original)
        try await cache.prepareDirectory()
        try Data(count: 1_000).write(to: cache.file(for: key.digest))
        _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)
        let whole = try await cache.lookup(key.digest)?.bytes

        // Act
        try Data(count: 0).write(to: cache.file(for: key.digest))
        let short = try await cache.lookup(key.digest)
        let fileLeft = FileManager.default.fileExists(atPath: cache.file(for: key.digest).path(percentEncoded: false))

        // Assert
        #expect(whole == 1_000)
        #expect(short == nil)
        #expect(!fileLeft)
        #expect(try await cache.bytes(in: .originals) == 0)
    }

    /// Clearing the cache with the user's consent deletes every file and row.
    @Test func clearingWithConsentDeletesEverything() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("c")), variant: .original)
        try await cache.prepareDirectory()
        try Data("x".utf8).write(to: cache.file(for: key.digest))
        _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)

        // Act
        try await cache.clear(DestructiveConsent(confirming: .mediaCache))

        // Assert
        #expect(try await cache.lookup(key.digest) == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.directory.path(percentEncoded: false)))
    }

    /// Clearing a cache whose folder refuses deletes: the rows are gone and the clear fails, so Settings can say the
    /// files stay. Before, the failure was swallowed and the size read zero while every file stayed on disk.
    @Test func clearingACacheWhoseFilesCannotBeDeletedFails() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("kept")), variant: .original)
        try await cache.prepareDirectory()
        let file = cache.file(for: key.digest)
        try Data("x".utf8).write(to: file)
        _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)
        let folder = file.deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)

        // Act
        let failed: Bool
        do {
            try await cache.clear(DestructiveConsent(confirming: .mediaCache))
            failed = false
        } catch {
            failed = true
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)

        // Assert
        #expect(failed)
        #expect(try await cache.lookup(key.digest) == nil)
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// A cache whose account cache directory is missing (the owner has not made it, or the logout wipe moved it away)
    /// fails every write as `io` and makes nothing: preparing a download, indexing, looking up and importing, whose source
    /// is consumed. Once the directory exists again the cache makes its folder inside it and works.
    @Test func aCacheWithoutItsAccountCacheDirectoryFailsAsIOAndMakesNothing() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let accountCaches = scratch.appending(path: "account", directoryHint: .isDirectory)
        let cache = DiskMediaCache(directory: accountCaches.appending(path: "media", directoryHint: .isDirectory))
        let key = try MediaResourceKey(source: .plain(try RepositoryHarness.uri("gone")), variant: .original)
        let source = scratch.appending(path: "upload.bin", directoryHint: .notDirectory)
        try Data("bytes".utf8).write(to: source)

        // Act
        let failures: [MediaStorageFailure?] = [
            await Self.failure { () async throws(MediaStorageFailure) in try await cache.prepareDirectory() },
            await Self.failure { () async throws(MediaStorageFailure) in _ = try await cache.lookup(key.digest) },
            await Self.failure { () async throws(MediaStorageFailure) in
                _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)
            },
            await Self.failure { () async throws(MediaStorageFailure) in
                _ = try await cache.importFile(source, as: key.digest, pool: .originals, content: .plainBytes)
            },
        ]
        let leftAfterFailures = FileManager.default.fileExists(atPath: accountCaches.path(percentEncoded: false))
        let sourceLeft = FileManager.default.fileExists(atPath: source.path(percentEncoded: false))
        try FileManager.default.createDirectory(at: accountCaches, withIntermediateDirectories: false)
        try await cache.prepareDirectory()
        try Data("bytes".utf8).write(to: cache.file(for: key.digest))
        let committed = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)

        // Assert
        #expect(failures == [.io, .io, .io, .io])
        #expect(!leftAfterFailures)
        #expect(!sourceLeft)
        #expect(committed.bytes == 5)
    }

    /// The storage failure `body` threw, or `nil` when it succeeded.
    private static func failure(_ body: () async throws(MediaStorageFailure) -> Void) async -> MediaStorageFailure? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }

    /// Decoded images are costed by their pixel bytes: an insert over the cap evicts the least recently used,
    /// a warning purges to a quarter of the cap (the most recent image here) and a critical event to nothing.
    @Test func decodedCacheEvictsByByteCostAndPurgesOnPressure() async throws {
        // Arrange
        let images = try (0..<5).map { index in
            try #require(ImageFixtures.image(width: 64, height: 64, shade: index).flatMap { DecodedImage(image: $0) })
        }
        let cost = images[0].cost
        let cache = DecodedImageCache(caps: DecodedCacheCaps(content: 4 * cost, avatars: cost))
        let entries = try (0..<5).map { index in
            DecodedEntry(
                key: try MediaResourceKey(source: .plain(try RepositoryHarness.uri("d\(index)")), variant: .original),
                target: try TargetPixels(64), role: .content)
        }
        for (image, entry) in zip(images.prefix(4), entries) {
            await cache.insert(.still(image), cost: image.cost, for: entry)
        }
        _ = await cache.image(for: entries[0])

        // Act
        await cache.insert(.still(images[4]), cost: cost, for: entries[4])
        let afterInsert = await cache.cost(of: .content)
        let evicted = await cache.image(for: entries[1])
        await cache.purge(.warning)
        let afterWarning = await cache.cost(of: .content)
        let kept = await cache.image(for: entries[4])
        await cache.purge(.critical)

        // Assert
        #expect(afterInsert == 4 * cost)
        #expect(evicted == nil)
        #expect(afterWarning == cost)
        #expect(kept == .still(images[4]))
        #expect(await cache.cost(of: .content) == 0)
    }

    /// After many uses, which leave the pool's order with far more stale records than entries, an insert over the cap
    /// still evicts exactly the least recently used image.
    @Test func decodedCacheEvictsTheLeastRecentlyUsedAfterManyUses() async throws {
        // Arrange
        let images = try (0..<5).map { index in
            try #require(ImageFixtures.image(width: 64, height: 64, shade: index).flatMap { DecodedImage(image: $0) })
        }
        let cost = images[0].cost
        let cache = DecodedImageCache(caps: DecodedCacheCaps(content: 4 * cost, avatars: cost))
        let entries = try (0..<5).map { index in
            DecodedEntry(
                key: try MediaResourceKey(source: .plain(try RepositoryHarness.uri("u\(index)")), variant: .original),
                target: try TargetPixels(64), role: .content)
        }
        for (image, entry) in zip(images.prefix(4), entries) {
            await cache.insert(.still(image), cost: image.cost, for: entry)
        }
        for _ in 0..<50 {
            for entry in entries.prefix(4) {
                _ = await cache.image(for: entry)
            }
        }
        for index in [0, 1, 3] {
            _ = await cache.image(for: entries[index])
        }

        // Act
        await cache.insert(.still(images[4]), cost: cost, for: entries[4])
        var held: [Bool] = []
        for entry in entries {
            held.append(await cache.image(for: entry) != nil)
        }

        // Assert
        #expect(held == [true, true, false, true, true])
        #expect(await cache.cost(of: .content) == 4 * cost)
    }
}
