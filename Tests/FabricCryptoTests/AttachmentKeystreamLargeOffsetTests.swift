import FabricCore
@testable import FabricCrypto
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Attachments past 2^31 and 2^32 bytes without a gigabyte of work (MEM-05, ES-B15; spec "Sending encrypted
/// attachments"): the keystream at an offset is the spec's 64-bit counter block of that offset, the offset arithmetic
/// refuses only a stream past 2^64 bytes, and a sparse file of four billion bytes or more is planned in 1 MiB ranges
/// whose last one is read at its own offset. The 4 GB transfer these replace took minutes; each check here is exact.
///
/// The reference keystream is built in the test from AES of explicit counter blocks: each 16-byte block is
/// `AESCTR.apply` of 16 zero bytes from that block as the initial counter, which is AES-ECB of the block (the primitive
/// checked against NIST SP 800-38A in `PrimitiveVectorTests`), so no offset arithmetic of the code under test is reused.
@Suite(.scratchDirectory)
struct AttachmentKeystreamLargeOffsetTests {
    /// The offsets where a 32-bit or signed 32-bit computation of the block index or the byte offset goes wrong.
    private static let offsets: [UInt64] = [(1 << 31) - 8, (1 << 32) - 16, 1 << 32, 1 << 36]

    /// At 2^31 - 8, 2^32 - 16, 2^32 and 2^36, 48 bytes from that offset are the plaintext XOR the reference keystream,
    /// for a Fabric IV (counter half zero) and for a received IV whose counter half wraps within its 64 bits.
    @Test func keystreamAtOffsetsPastThirtyTwoBitsIsTheCounterBlockOfThatOffset() throws {
        // Arrange
        let plaintext = (0..<48).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
        let ivs = [try AESBlock(Array(repeating: 0x5A, count: 8) + Array(repeating: 0, count: 8)), try AESBlock(Array(repeating: 0xC3, count: 8) + Array(repeating: 0xFF, count: 8))]
        var generator = SplitMix64(seed: 0x0FF5E7)
        let key = AttachmentKey(using: &generator)

        // Act
        let produced = try ivs.flatMap { iv in
            try Self.offsets.map { try AttachmentKeystream(key: key, iv: iv).apply(plaintext, at: $0) }
        }
        let expected = try ivs.flatMap { iv in
            try Self.offsets.map { try Self.reference(plaintext, key: key, iv: iv, at: $0) }
        }

        // Assert
        #expect(produced == expected)
        #expect(Set(produced).count == produced.count)
    }

    /// Advancing the offset reaches exactly 2^32 from 2^32 - 1 and 2^64 - 1 from 4 bytes before it; one byte more than
    /// 2^64 - 1 is `streamTooLong`, never a wrapped offset that would reuse keystream.
    @Test func offsetAdvancesPastThirtyTwoBitsAndRefusesOnlyAStreamPastSixtyFourBits() throws {
        // Arrange
        let below32 = UInt64(UInt32.max)
        let nearEnd = UInt64.max - 4

        // Act
        let past32 = try AttachmentKeystream.advance(below32, by: 1)
        let atEnd = try AttachmentKeystream.advance(nearEnd, by: 4)
        let beyond = Result { () throws(AttachmentCipherError) in try AttachmentKeystream.advance(nearEnd, by: 5) }

        // Assert
        #expect(past32 == 1 << 32)
        #expect(atEnd == UInt64.max)
        #expect(throws: AttachmentCipherError.streamTooLong) { try beyond.get() }
    }

    /// Sparse files of 4,000,000,001 bytes (past four gigabytes) and 2^32 + 17 bytes (past four gibibytes): the source
    /// reports the exact size, the cipher plans contiguous 1 MiB ranges covering it (3,815 and 4,097 of them), the last
    /// range is read at its own offset with the bytes written there, and the keystream applied to it from that offset
    /// matches the reference at its first and its last 48 bytes, so the last megabyte of such a file is encrypted with
    /// its own counter blocks.
    @Test(arguments: [4_000_000_001, (1 << 32) + 17])
    func sizesAboveFourGigabytesKeepTheirOffsets(size: Int) throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "sparse").appending(path: "large.bin")
        let tail = (0..<17).map { UInt8(truncatingIfNeeded: 0xA0 &+ $0) }
        try Self.writeSparse(size: size, tail: tail, to: file)
        var generator = SplitMix64(seed: 0x4_0000_0001)
        let key = AttachmentKey(using: &generator)
        let iv = try AESBlock(Array(repeating: 0x21, count: 8) + Array(repeating: 0, count: 8))

        // Act
        let source = try FileByteSource(url: file)
        let ranges = AttachmentCipher.ranges(of: source.byteCount, chunkSize: AttachmentCipher.chunkSize)
        let last = try #require(ranges.last)
        let lastChunk = try source.read(last)
        let ciphertext = try AttachmentKeystream(key: key, iv: iv).apply(lastChunk, at: UInt64(last.lowerBound))

        // Assert
        let chunk = AttachmentCipher.chunkSize
        #expect(source.byteCount == size)
        #expect(ranges.count == (size + chunk - 1) / chunk)
        #expect(ranges.first?.lowerBound == 0)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound && $0.count == chunk })
        #expect(last == ((size - 1) / chunk * chunk)..<size)
        #expect(Array(lastChunk.suffix(tail.count)) == tail)
        #expect(lastChunk.dropLast(tail.count).allSatisfy { $0 == 0 })
        let edge = min(48, lastChunk.count)
        #expect(Array(ciphertext.prefix(edge)) == (try Self.reference(Array(lastChunk.prefix(edge)), key: key, iv: iv, at: UInt64(last.lowerBound))))
        #expect(Array(ciphertext.suffix(edge)) == (try Self.reference(Array(lastChunk.suffix(edge)), key: key, iv: iv, at: UInt64(size - edge))))
    }

    /// `input` XOR the keystream from byte `offset` of a file with `key` and `iv`, block by block from explicit counter
    /// blocks: the IV's first 8 bytes, then its counter half plus the block index, wrapping within 64 bits (the spec's
    /// 64-bit counter), each block AES-ECB of that counter block.
    private static func reference(_ input: [UInt8], key: AttachmentKey, iv: AESBlock, at offset: UInt64) throws -> [UInt8] {
        let aes = try AES256Key(key.secret)
        let skip = Int(offset % 16)
        let firstBlock = offset / 16
        let blocks = (skip + input.count + 15) / 16
        var keystream: [UInt8] = []
        for index in 0..<UInt64(blocks) {
            let counter = iv.bytes.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } &+ firstBlock &+ index
            let block = Array(iv.bytes.prefix(8)) + (0..<8).reversed().map { UInt8(truncatingIfNeeded: counter >> (8 * UInt64($0))) }
            keystream += try AESCTR.apply(key: aes, iv: try AESBlock(block), to: Array(repeating: 0, count: 16))
        }
        return zip(input, keystream.dropFirst(skip)).map { $0 ^ $1 }
    }

    /// Makes `url` a sparse file of `size` bytes, zero except `tail`, written as its last bytes.
    private static func writeSparse(size: Int, tail: [UInt8], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw SparseFileError.notCreated
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(size))
        try handle.seek(toOffset: UInt64(size - tail.count))
        try handle.write(contentsOf: tail)
    }
}

/// Why the sparse file could not be made.
private enum SparseFileError: Error {
    /// The file was not created.
    case notCreated
}
