import FabricAPI
import FabricCore
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// FabricMedia's census choke points (backbone 6.4, CR-W13-70): the decoded-image cache's entries and bytes, the disk
/// cache's indexed files, and a preparation's cipher chunks, in-memory image copy and open staging files each count
/// while held and return to the baseline once released.
@Suite(.scratchDirectory) struct MediaCensusTests {
    /// Decoded entries.
    private static let decodedEntries = CensusMeasure.live(CensusName("cache.decodedImages.entries"))
    /// Decoded bytes.
    private static let decodedBytes = CensusName("cache.decodedImages.bytes")
    /// Indexed files.
    private static let diskEntries = CensusMeasure.live(CensusName("cache.media.entries"))

    /// Three decodes count three entries and their pixel bytes; an eviction by the cap and a critical purge each move the
    /// census with the cache, which ends back at the baseline with nothing held.
    @Test func decodedCacheCountsItsEntriesAndBytesBackToNothing() async throws {
        // Arrange
        let images = try (0..<3).map { index in
            try #require(ImageFixtures.image(width: 32, height: 32, shade: index).flatMap { DecodedImage(image: $0) })
        }
        let cost = images[0].cost
        let census = ResourceCensus.standalone()
        let cache = DecodedImageCache(caps: DecodedCacheCaps(content: 2 * cost, avatars: cost), census: census)
        let entries = try (0..<3).map { index in
            DecodedEntry(
                key: try MediaResourceKey(source: .plain(try RepositoryHarness.uri("census\(index)")), variant: .original),
                target: try TargetPixels(32), role: .content)
        }
        let before = census.snapshot()

        // Act
        for (image, entry) in zip(images, entries) {
            await cache.insert(.still(image), cost: cost, for: entry)
        }
        let full = census.snapshot()
        await cache.purge(.critical)

        // Assert
        #expect(full[Self.decodedEntries] == 2)
        #expect(full[.heldBytes(Self.decodedBytes)] == 2 * cost)
        #expect(census.heldBytes(Self.decodedBytes).peak == 2 * cost)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Two committed files count two indexed entries; removing them takes the count back to the baseline.
    @Test func diskCacheCountsItsIndexedFilesUntilTheyAreRemoved() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let census = ResourceCensus.standalone()
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"), census: census)
        let keys = try (0..<2).map { try MediaResourceKey(source: .plain(try RepositoryHarness.uri("f\($0)")), variant: .original) }
        try await cache.prepareDirectory()
        let before = census.snapshot()
        for key in keys {
            try Data(count: 64).write(to: cache.file(for: key.digest))
            _ = try await cache.commit(key.digest, pool: .originals, content: .plainBytes)
        }
        let indexed = census.snapshot()[Self.diskEntries]

        // Act
        for key in keys {
            try await cache.remove(key.digest)
        }

        // Assert
        #expect(indexed == 2)
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// Preparing a file stages it through the cipher: its chunks and the staging file were held while it ran, and once
    /// the plan is returned nothing is held or open.
    @Test func preparationReleasesItsChunksAndClosesItsStagingFile() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let document = scratch.appending(path: "notes.txt")
        try Data(repeating: UInt8(ascii: "n"), count: 3 * 1_024 * 1_024).write(to: document)
        let census = ResourceCensus.standalone()
        let preparer = MediaPreparer(
            staging: scratch.appending(path: "accounts/k/staging"), temporary: TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 9),
            mediaConfig: .unknown(.notYetLoaded), census: census)
        let before = census.snapshot()

        // Act
        _ = try await preparer.prepare(document, name: "notes.txt")

        // Assert
        let chunks = census.heldBytes(CensusName("crypto.attachmentChunks"))
        #expect(chunks.reading == HeldReading(current: 0, peak: 2 * 1_024 * 1_024, imbalances: 0))
        #expect(census.snapshot().counts.keys.contains(.live(CensusName("files.open"))))
        #expect(try census.snapshot().difference(from: before).isEmpty)
    }

    /// A still image is rewritten without its location into memory: the copy is held while it is staged and released
    /// with the plan.
    @Test func preparationReleasesTheInMemoryCopyOfAnImage() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "photo.jpg")
        try ImageFixtures.jpeg(width: 400, height: 300, location: .at(latitude: 51.5, longitude: 0.12), comment: "census").write(to: photo)
        let census = ResourceCensus.standalone()
        let preparer = MediaPreparer(
            staging: scratch.appending(path: "accounts/k/staging"), temporary: TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 9),
            mediaConfig: .unknown(.notYetLoaded), census: census)

        // Act
        _ = try await preparer.prepare(photo, name: "photo.jpg")

        // Assert
        let copy = census.heldBytes(CensusName("media.preparedImage"))
        #expect(copy.current == 0)
        #expect(copy.peak > 0)
        #expect(copy.reading.imbalances == 0)
    }
}
