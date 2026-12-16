import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

/// The attachment cipher's census meter (backbone 6.4, CR-W13-70): a whole-file pass holds each chunk it read and the
/// chunk it made of it until the sink took them, so `crypto.attachmentChunks` peaks at two chunks for a file of any size
/// and reads zero once the pass returned; and a key export reader holds at most one piece of text and one session.
struct CipherCensusTests {
    /// The meter of the cipher's chunks.
    private static let chunks = CensusName("crypto.attachmentChunks")

    /// Encrypting 10 KiB and 80 KiB in 1 KiB chunks both peak at two chunks (the plaintext read and its ciphertext) and
    /// leave nothing held.
    @Test func encryptionHoldsTwoChunksAtAnyFileSize() throws {
        // Arrange
        let small = ResourceCensus.standalone()
        let large = ResourceCensus.standalone()
        var smallSink = MemoryAttachmentSink()
        var largeSink = MemoryAttachmentSink()

        // Act
        _ = try AttachmentCipher.encrypt(source: FilledSource(byteCount: 10 * 1_024), into: &smallSink, chunkSize: 1_024, census: small)
        _ = try AttachmentCipher.encrypt(source: FilledSource(byteCount: 80 * 1_024), into: &largeSink, chunkSize: 1_024, census: large)

        // Assert
        #expect(small.heldBytes(Self.chunks).reading == HeldReading(current: 0, peak: 2_048, imbalances: 0))
        #expect(large.heldBytes(Self.chunks).reading == HeldReading(current: 0, peak: 2_048, imbalances: 0))
        #expect(largeSink.bytes.count == 80 * 1_024)
    }

    /// Decrypting peaks at the ciphertext chunk and the plaintext the decryptor made of it, and leaves nothing held, the
    /// hash matching or not.
    @Test func decryptionHoldsTwoChunksAndReleasesThemWhateverTheHash() throws {
        // Arrange
        var ciphertextSink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: FilledSource(byteCount: 20 * 1_024), into: &ciphertextSink, chunkSize: 1_024)
        let ciphertext = BytesSource(bytes: ciphertextSink.bytes)
        let tampered = BytesSource(bytes: ciphertextSink.bytes.enumerated().map { $0.offset == 5_000 ? $0.element ^ 1 : $0.element })
        let intact = ResourceCensus.standalone()
        let altered = ResourceCensus.standalone()

        // Act
        let matched = try AttachmentCipher.decrypt(
            source: ciphertext, encryption: encryption, into: MemoryAttachmentSink(), chunkSize: 1_024, census: intact)
        let mismatched = try AttachmentCipher.decrypt(
            source: tampered, encryption: encryption, into: MemoryAttachmentSink(), chunkSize: 1_024, census: altered)

        // Assert
        #expect(Self.matches(matched))
        #expect(!Self.matches(mismatched))
        #expect(intact.heldBytes(Self.chunks).reading == HeldReading(current: 0, peak: 2_048, imbalances: 0))
        #expect(altered.heldBytes(Self.chunks).reading == HeldReading(current: 0, peak: 2_048, imbalances: 0))
    }

    /// While a key export streams in pieces the decryptor holds no more than one piece, the header, the trailer and one
    /// session between calls, at 4 and at 40 sessions alike (`ImportKeysJob` meters this as `e2ee.keyExportReader`).
    @Test func keyExportDecryptorBuffersAtMostOnePieceAtAnyFileSize() throws {
        // Arrange
        var generator = SplitMix64(seed: 0xCE5)
        let session = Array(repeating: UInt8(ascii: "k"), count: 200)
        let small = try Self.export(sessions: 4, session: session, generator: &generator)
        let large = try Self.export(sessions: 40, session: session, generator: &generator)

        // Act
        let smallPeak = try Self.peakBuffered(small, pieceSize: 512)
        let largePeak = try Self.peakBuffered(large, pieceSize: 512)

        // Assert
        let bound = 512 + 37 + 32 + 2 * session.count
        #expect(smallPeak > 0)
        #expect(smallPeak <= bound)
        #expect(largePeak <= bound)
    }

    /// Whether a verdict is `hashMatches`.
    private static func matches(_ verdict: AttachmentVerdict<MemoryAttachmentSink>) -> Bool {
        if case .hashMatches = verdict {
            return true
        }
        return false
    }

    /// An export of `sessions` copies of `session` (a JSON string, so the array splits on it) at one KDF round.
    private static func export(sessions: Int, session: [UInt8], generator: inout SplitMix64) throws -> [UInt8] {
        var writer = try KeyExportWriter(passphrase: Passphrase("census"), rounds: 1, using: &generator)
        let element = Array("\"".utf8) + session + Array("\"".utf8)
        let body = try (0..<sessions).flatMap { _ in try writer.write(session: SecretBytes(element)) }
        return body + (try writer.finish())
    }

    /// The most bytes the decryptor held between two calls while both passes read `file` in pieces of `pieceSize`.
    private static func peakBuffered(_ file: [UInt8], pieceSize: Int) throws -> Int {
        let pieces = stride(from: 0, to: file.count, by: pieceSize).map { Array(file[$0..<min($0 + pieceSize, file.count)]) }
        var verifier = KeyExportVerifier(passphrase: Passphrase("census"))
        for piece in pieces {
            try verifier.consume(piece)
        }
        var decryptor = KeyExportDecryptor(verified: try verifier.finish())
        var peak = 0
        for piece in pieces {
            _ = try decryptor.decrypt(piece)
            peak = max(peak, decryptor.bufferedBytes)
        }
        return peak
    }
}

/// A source of `byteCount` bytes, each its offset's low byte, made only for the ranges read.
private struct FilledSource: JSONByteSource {
    /// The bytes it holds.
    let byteCount: Int

    /// The bytes of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        range.map { UInt8(truncatingIfNeeded: $0) }
    }
}

/// A source over bytes in memory.
private struct BytesSource: JSONByteSource {
    /// The bytes.
    let bytes: [UInt8]

    /// The number of bytes.
    var byteCount: Int { bytes.count }

    /// The bytes of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        Array(bytes[range])
    }
}
