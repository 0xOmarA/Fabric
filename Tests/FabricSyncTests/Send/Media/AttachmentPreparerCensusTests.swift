import FabricAPI
import FabricCore
import FabricCrypto
import FabricProtocol
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The attachment preparation core's census choke points (backbone 6.4, CR-W13-70, CR-W12-60): every file it stages
/// through FabricAPI's staging writer meters its cipher chunks in `crypto.attachmentChunks` and its open file in
/// `files.open` of the preparer's census, and both are back at the baseline once the preparation returns. A still
/// image's GPS-free rewrite streams into the staged file through the same meter, so no copy of it is held anywhere.
@Suite(.scratchDirectory) struct AttachmentPreparerCensusTests {
    /// The cipher's meter.
    private static let chunks = CensusName("crypto.attachmentChunks")
    /// Open files.
    private static let openFiles = CensusMeasure.live(CensusName("files.open"))

    /// A 3 MiB file is staged chunk by chunk: the meter peaks at one plaintext chunk and the ciphertext made of it
    /// (2 MiB, whatever the file's size), and once the attachment is returned no chunk is held, the staging file is
    /// closed and the census is where it started.
    @Test func fileStagingHoldsTwoChunksAtMostAndEndsAtTheBaseline() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "census")
        let document = scratch.appending(path: "notes.txt")
        try Data(repeating: UInt8(ascii: "n"), count: 3 * AttachmentCipher.chunkSize).write(to: document)
        let staging = try Self.staging(in: scratch)
        let census = ResourceCensus.standalone()
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded), census: census)
        let before = census.snapshot()

        // Act
        let prepared = try await preparer.prepareFile(.file(document), name: "notes.txt")
        let after = census.snapshot()

        // Assert
        #expect(prepared.size.value == Int64(3 * AttachmentCipher.chunkSize))
        #expect(census.heldBytes(Self.chunks).reading == HeldReading(current: 0, peak: 2 * AttachmentCipher.chunkSize, imbalances: 0))
        #expect(after.counts.keys.contains(Self.openFiles))
        #expect(try after.difference(from: before).isEmpty)
    }

    /// A still photo's GPS-free rewrite is encrypted as ImageIO writes it, through the preparer's meter: the meter peaks
    /// above what staging the thumbnail alone holds (its plaintext and ciphertext), stays within two chunks, and once the
    /// image is returned nothing is held, no file is open and the census is where it started.
    @Test func stillImageRewriteStreamsThroughTheChunkMeterAndEndsAtTheBaseline() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "census")
        let photo = scratch.appending(path: "photo.jpg")
        try PhotoFixtures.jpeg(width: 4_000, height: 3_000, location: .at(latitude: 51.5, longitude: 0.12)).write(to: photo)
        let staging = try Self.staging(in: scratch)
        let census = ResourceCensus.standalone()
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded), census: census)
        let before = census.snapshot()

        // Act
        let preparation = try await preparer.prepare(.file(photo), name: "photo.jpg", budget: .interface)
        let after = census.snapshot()

        // Assert
        guard case .prepared(let prepared) = preparation, case .staged(let thumbnail, _) = prepared.thumbnail else {
            Issue.record("expected an image with a staged thumbnail, got \(preparation)")
            return
        }
        let reading = census.heldBytes(Self.chunks).reading
        #expect(reading.current == 0)
        #expect(reading.imbalances == 0)
        #expect(reading.peak > 2 * Int(thumbnail.size))
        #expect(reading.peak <= 2 * AttachmentCipher.chunkSize)
        #expect(after.counts.keys.contains(Self.openFiles))
        #expect(try after.difference(from: before).isEmpty)
    }

    /// An account's staging folder under `scratch`, its account directory present.
    private static func staging(in scratch: URL) throws -> AccountFolder {
        let staging = AccountFolder(["staging"], in: scratch.appending(path: "accounts/k"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        return staging
    }
}
