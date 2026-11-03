import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
@testable import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// An encrypted attachment is staged and opened in chunks whatever its size (MEM-05, ES-B15, ES 1.5.6 and 1.5.7), as
/// exact counts: the cipher's held bytes (`crypto.attachmentChunks`) peak at the chunk read and the chunk made of it, for
/// a file of 4 MiB and of 64 MiB alike (sixteen times the chunks; a 256 MiB file takes over two seconds of a debug
/// build's disk writes and hashing, and proves nothing the ratio does not), and every chunk a file sink was given is on disk before the next one is read.
/// They replace the 4 GB transfer whose footprint growth, sampled in a child process, depended on the allocator's mode;
/// the upload body and the download file are `ResponseCollectorHoldingTests`', the offsets past 2^32
/// `AttachmentKeystreamLargeOffsetTests`'.
@Suite(.scratchDirectory)
struct TransferStreamingTests {
    /// The cipher's meter.
    private static let chunks = CensusName("crypto.attachmentChunks")
    /// Bytes written into the sparse source at a few offsets, so a chunk read or written at the wrong offset shows.
    private static let marker = Array("fabric-transfer".utf8)

    /// A sparse file of 4 MiB or 64 MiB is staged as ciphertext by the staging writer both preparers stage through
    /// (FabricMedia's video and audio branch and FabricSync's attachment core) and then opened from the cache
    /// as a decrypted temporary file: both passes hold at most two chunks (2 MiB) and nothing once they returned, no
    /// file stays open, and the opened file has the source's size and its marked bytes at their offsets.
    @Test(arguments: [4 << 20, 64 << 20])
    func encryptedTransferHoldsTheSameBoundedBytesWhateverTheFileSize(size: Int) async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "transfer")
        let source = scratch.appending(path: "archive.bin")
        let offsets = [AttachmentCipher.chunkSize - 7, size / 2, size - Self.marker.count]
        try Self.writeSparse(size: size, markers: offsets, to: source)
        let staging = AccountFolder(["staging"], in: scratch.appending(path: "accounts/k"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 11)
        let census = ResourceCensus.standalone()

        // Act
        let content = try StagingWriter.stage(try FileByteSource(url: source), in: staging, census: census)
        let staged = census.heldBytes(Self.chunks).reading
        census.heldBytes(Self.chunks).resetPeak()
        let opened = try await AttachmentReader.plaintext(of: try Self.cached(content, in: scratch), use: .openFile, area: area, census: census)
        let read = census.heldBytes(Self.chunks).reading
        let file = try Self.temporaryFile(opened)
        let openedSize = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int
        let marked = try offsets.map { try Self.bytes(of: file, at: $0, count: Self.marker.count) }
        opened.close()

        // Assert
        let twoChunks = HeldReading(current: 0, peak: 2 * AttachmentCipher.chunkSize, imbalances: 0)
        #expect(staged == twoChunks)
        #expect(read == twoChunks)
        #expect(content.file.byteCount == UInt64(size))
        #expect(openedSize == size)
        #expect(marked == Array(repeating: Self.marker, count: offsets.count))
        #expect(census.snapshot()[.live(CensusName("files.open"))] == 0)
    }

    /// Encrypting 3 MiB + 17 bytes into a file sink and decrypting the result into another, every read of the source
    /// finds the sink's file already holding every chunk written before it (0, 1, 2 and 3 MiB), and both files end with
    /// all their bytes: no chunk waits in memory for a later write.
    @Test func everyChunkIsOnDiskBeforeTheNextIsRead() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "sinks")
        let size = 3 * AttachmentCipher.chunkSize + 17
        let plaintext = Data((0..<(size / 4_096 + 1)).flatMap { [UInt8](repeating: UInt8(truncatingIfNeeded: $0 &* 31 &+ 7), count: 4_096) }.prefix(size))
        let ciphertextURL = scratch.appending(path: "staged.bin")
        let plaintextURL = scratch.appending(path: "opened.bin")
        var stagedSink = try FileAttachmentSink.create(at: ciphertextURL)
        let encryptingSource = WatchingSource(data: plaintext, watching: ciphertextURL)

        // Act
        let encryption = try AttachmentCipher.encrypt(source: encryptingSource, into: &stagedSink)
        try stagedSink.finish()
        let decryptingSource = WatchingSource(data: try Data(contentsOf: ciphertextURL), watching: plaintextURL)
        let verdict = try AttachmentCipher.decrypt(
            source: decryptingSource, encryption: encryption, into: try FileAttachmentSink.create(at: plaintextURL))
        guard case .hashMatches(let openedSink) = verdict else {
            Issue.record("the staged ciphertext did not hash as encrypted")
            return
        }
        try openedSink.finish()

        // Assert
        let written = [0, 1, 2, 3].map { $0 * AttachmentCipher.chunkSize }
        #expect(encryptingSource.sizesAtReads == written)
        #expect(decryptingSource.sizesAtReads == written)
        #expect(try Data(contentsOf: plaintextURL) == plaintext)
    }

    /// The staged ciphertext as the cache holds an encrypted download of it.
    private static func cached(_ staged: StagedCiphertext, in scratch: URL) throws -> CachedMedia {
        let key = try MediaResourceKey(
            source: .encrypted(EncryptedFileRef(uri: try RepositoryHarness.uri("transfer"), encryption: staged.encryption)), variant: .original)
        return CachedMedia(key: key, file: CachedFile(url: staged.file.url, bytes: Int64(staged.file.byteCount), content: .ciphertext))
    }

    /// The temporary file a plaintext was opened into.
    private static func temporaryFile(_ plaintext: Plaintext) throws -> URL {
        guard case .temporary(let file) = plaintext else {
            throw TransferStreamingError.notATemporaryFile
        }
        return file.url
    }

    /// Makes `url` a sparse file of `size` bytes, zero except the marker at each of `offsets`.
    private static func writeSparse(size: Int, markers offsets: [Int], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw TransferStreamingError.notCreated
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
        for offset in offsets {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: marker)
        }
    }

    /// `count` bytes of `url` from `offset`.
    private static func bytes(of url: URL, at offset: Int, count: Int) throws -> [UInt8] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return Array(try handle.read(upToCount: count) ?? Data())
    }
}

/// A source over bytes in memory that, on every read, records the size of the file a sink is writing.
private final class WatchingSource: JSONByteSource, Sendable {
    /// The bytes.
    private let data: Data
    /// The sink's file.
    private let watched: URL
    /// The watched file's size at each read, in order.
    private let sizes = Mutex<[Int]>([])

    /// A source of `data` watching `watched`.
    init(data: Data, watching watched: URL) {
        self.data = data
        self.watched = watched
    }

    /// The number of bytes.
    var byteCount: Int { data.count }

    /// The watched file's size at each read so far.
    var sizesAtReads: [Int] {
        sizes.withLock { $0 }
    }

    /// The bytes of `range`, after recording the watched file's size.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        let size = (try? FileManager.default.attributesOfItem(atPath: watched.path(percentEncoded: false))[.size] as? Int) ?? -1
        sizes.withLock { $0.append(size) }
        guard range.lowerBound >= 0, range.upperBound <= data.count else {
            throw .unreadable(offset: range.lowerBound)
        }
        return Array(data[range])
    }
}

/// Why a transfer step could not be checked.
private enum TransferStreamingError: Error {
    /// The source file was not created.
    case notCreated
    /// The plaintext was not opened into a temporary file.
    case notATemporaryFile
}
