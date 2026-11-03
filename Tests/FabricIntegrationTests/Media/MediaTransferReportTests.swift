import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// ES-B15 `media.transfer4G` as release-report figures (MEM-05; owner decision 18, docs/TESTING.md rule 4): a
/// 4,000,000,000-byte file staged as ciphertext and opened again as a decrypted file, with the process's footprint
/// growth over its value before the transfer and the time of each half. It replaces the deleted
/// `MediaTransferLongTests`, whose footprint oracle depended on whether the allocator returned freed buffers. What
/// gates ES-B15 is counted: `TransferStreamingTests`, `AttachmentStreamingAccountingTests`,
/// `AttachmentKeystreamLargeOffsetTests` and `ResponseCollectorHoldingTests` (CR-W13-85).
///
/// Weaker than the deleted run, and said so in the report: the bytes do not cross a server (the transport's body
/// handling is `ResponseCollectorHoldingTests`'), and the footprint is sampled at every 1 MiB read of either half, so a
/// peak between two reads is missed. The halves are the passes production runs, `StagingWriter.stage` and the cipher's
/// whole-file decryption into a file sink that `AttachmentReader` opens a file with. The run still fails when the
/// opened file does not match the staged ciphertext's hash or size. Every copy is deleted once the next half holds the
/// bytes, so the disk peak is about 8 GB. Only `scripts/test.sh report` runs it (`.reportRun`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct MediaTransferReportTests {
    /// The size of the transferred file.
    private static let size = 4_000_000_000
    /// The cipher's meter.
    private static let chunks = CensusName("crypto.attachmentChunks")

    /// The file is staged and opened with the cipher holding two chunks at most, the opened file has the source's
    /// size, and the largest footprint seen at any chunk read over the footprint before the transfer is reported
    /// (target 64 MB) with the time of each half.
    @Test func encryptedFourGigabyteTransferFootprintReport() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "transfer-4g")
        let source = scratch.appending(path: "source.bin")
        try Self.writeSparse(size: Self.size, to: source)
        let staging = AccountFolder(["staging"], in: scratch.appending(path: "accounts/k"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        let opened = scratch.appending(path: "opened.bin")
        let census = ResourceCensus.standalone()
        let sampler = try FootprintAtReads()

        // Act
        let stageStart = ContinuousClock.now
        let staged = try StagingWriter.stage(SampledSource(try FileByteSource(url: source), sampler: sampler), in: staging, census: census)
        let stageTime = stageStart.duration(to: ContinuousClock.now)
        try FileManager.default.removeItem(at: source)
        let openStart = ContinuousClock.now
        let verdict = try AttachmentCipher.decrypt(
            source: SampledSource(try FileByteSource(url: staged.file.url), sampler: sampler), encryption: staged.encryption,
            into: try FileAttachmentSink.create(at: opened, census: census), census: census)
        guard case .hashMatches(let sink) = verdict else {
            Issue.record("the staged ciphertext did not hash as encrypted")
            return
        }
        try sink.finish()
        let openTime = openStart.duration(to: ContinuousClock.now)
        let openedSize = try FileManager.default.attributesOfItem(atPath: opened.path(percentEncoded: false))[.size] as? Int
        try FileManager.default.removeItem(at: staged.file.url)
        try FileManager.default.removeItem(at: opened)

        // Assert
        #expect(staged.file.byteCount == UInt64(Self.size))
        #expect(openedSize == Self.size)
        #expect(census.heldBytes(Self.chunks).reading == HeldReading(current: 0, peak: 2 * AttachmentCipher.chunkSize, imbalances: 0))
        try ReportRun.record(
            try ReportFigure(
                scenario: "media.transfer4G.footprintGrowth", unit: .bytes, samples: [sampler.growth], target: FigureTarget(.median, limit: 64 << 20)))
        try ReportRun.record(try ReportFigure(scenario: "media.transfer4G.stage", durations: [stageTime]))
        try ReportRun.record(try ReportFigure(scenario: "media.transfer4G.open", durations: [openTime]))
    }

    /// Makes `url` a sparse file of `size` zero bytes, so writing the source costs neither disk nor footprint.
    private static func writeSparse(size: Int, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw TransferReportError.notCreated
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
    }
}

/// The largest footprint read at any chunk read of a transfer, over the footprint before it.
private final class FootprintAtReads: Sendable {
    /// The footprint when the sampler was made.
    private let baseline: UInt64
    /// The largest footprint read since.
    private let peak: Mutex<UInt64>

    /// A sampler whose baseline is the footprint now.
    init() throws {
        let now = try ProcessFootprint.read().current
        baseline = now
        peak = Mutex(now)
    }

    /// Reads the footprint and keeps it when it is the largest so far; a failed reading is a failed report.
    func sample() throws(JSONByteSourceError) {
        let current: UInt64
        do {
            current = try ProcessFootprint.read().current
        } catch {
            throw .unreadable(offset: 0)
        }
        peak.withLock { $0 = max($0, current) }
    }

    /// The largest growth over the baseline, in bytes.
    var growth: Int64 {
        Int64(clamping: peak.withLock { $0 } - baseline)
    }
}

/// A source that reads the footprint before every read it passes on.
private struct SampledSource: JSONByteSource {
    /// The source read.
    let base: FileByteSource
    /// Where each read's footprint goes.
    let sampler: FootprintAtReads

    /// `base`, sampled into `sampler`.
    init(_ base: FileByteSource, sampler: FootprintAtReads) {
        self.base = base
        self.sampler = sampler
    }

    /// The source's size.
    var byteCount: Int { base.byteCount }

    /// The bytes of `range`, after a footprint sample.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        try sampler.sample()
        return try base.read(range)
    }
}

/// Why the report could not run.
private enum TransferReportError: Error {
    /// The source file was not created.
    case notCreated
}
