import FabricAPI
import FabricCore
import FabricMedia
import Foundation
import Testing

/// The disk cache with its SQLite index and the decoded-image cache (ES 1.5.3).
struct MediaCacheTests {
    /// A pool over budget evicts least recently used files down to 80% of its budget, keeps the file just
    /// committed and the file read most recently (its batched access is written before eviction), and
    /// leaves other pools alone.
    @Test func poolOverBudgetEvictsLeastRecentlyUsedToEightyPercent() async throws {
        // Arrange
        let scratch = try Scratch()
        let cache = DiskMediaCache(directory: scratch.url.appending(path: "media"), budgets: CacheBudgets([.thumbnails: 1_000]))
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
        let scratch = try Scratch()
        let cache = DiskMediaCache(directory: scratch.url.appending(path: "media"))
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

    /// Clearing the cache with the user's consent deletes every file and row.
    @Test func clearingWithConsentDeletesEverything() async throws {
        // Arrange
        let scratch = try Scratch()
        let cache = DiskMediaCache(directory: scratch.url.appending(path: "media"))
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
}

/// A scratch folder deleted when the value is released.
final class Scratch {
    /// The folder.
    let url: URL

    /// A fresh folder.
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "fabric-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// Deletes the folder.
    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
