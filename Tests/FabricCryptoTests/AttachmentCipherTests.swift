import FabricCore
import FabricCrypto
import Testing

/// The streaming attachment cipher's local properties (weaker oracle: FabricCrypto's AES-CTR primitive,
/// checked against NIST SP 800-38A in `PrimitiveVectorTests`, and CryptoKit's SHA-256; interoperability is
/// `attachmentsInteropBothDirections` against nio).
struct AttachmentCipherTests {
    /// The same key and IV give the same ciphertext and hash whether the file is fed whole or in chunks of
    /// 1, 15, 17 and 4,096 bytes; the ciphertext is AES-256-CTR from the IV, the IV's counter half is zero,
    /// and the hash is the SHA-256 of the ciphertext.
    @Test func ciphertextAndHashDoNotDependOnChunking() throws {
        // Arrange
        var source = SeededGenerator(seed: 0xA77_5001)
        let plaintext = RandomBytes.bytes(count: 100_003, using: &source)
        let sizes = [1, 15, 17, 4_096]
        let chunks = Self.chunks(of: plaintext, sizes: sizes)

        // Act
        var wholeGenerator = SeededGenerator(seed: 7)
        var whole = try AttachmentEncryptor(using: &wholeGenerator)
        let wholeCiphertext = try whole.encrypt(plaintext)
        let wholeResult = whole.finish()
        var chunkedGenerator = SeededGenerator(seed: 7)
        var chunked = try AttachmentEncryptor(using: &chunkedGenerator)
        let chunkedCiphertext = try chunks.flatMap { try chunked.encrypt($0) }
        let chunkedResult = chunked.finish()
        var keyGenerator = SeededGenerator(seed: 7)
        let reference = try AESCTR.apply(
            key: try AES256Key(RandomBytes.secret(count: 32, using: &keyGenerator)), iv: wholeResult.iv, to: plaintext)

        // Assert
        #expect(chunkedCiphertext == wholeCiphertext)
        #expect(chunkedResult == wholeResult)
        #expect(wholeCiphertext == reference)
        #expect(wholeResult.iv.bytes.suffix(8) == Array(repeating: 0, count: 8))
        #expect(wholeResult.ciphertextSHA256 == SHA256Digest.hash(wholeCiphertext))
    }

    /// Decryption in chunks of any size yields the plaintext with `hashMatches`; one flipped ciphertext byte
    /// yields `hashMismatch`, which carries no sink, after the sink was told to discard what it was given, so
    /// no plaintext of a tampered file reaches the caller or stays in staging.
    @Test func decryptionReleasesPlaintextOnlyForTheExpectedHash() throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xA77_5002)
        let plaintext = RandomBytes.bytes(count: 70_001, using: &generator)
        var encryptor = try AttachmentEncryptor(using: &generator)
        let ciphertext = try encryptor.encrypt(plaintext)
        let encryption = encryptor.finish()
        let tampered = ciphertext.enumerated().map { $0.offset == 50_000 ? $0.element ^ 0x80 : $0.element }

        // Act
        let verdicts = try [1, 16, 999, 70_001].map { size in
            try Self.decrypt(Self.chunks(of: ciphertext, sizes: [size]), encryption: encryption)
        }
        let tamperedVerdict = try Self.decrypt(Self.chunks(of: tampered, sizes: [4_096]), encryption: encryption)
        let log = SinkLog()
        var recorded = AttachmentDecryptor(encryption: encryption, sink: RecordingSink(log: log))
        try Self.chunks(of: tampered, sizes: [40_000]).forEach { try recorded.decrypt($0) }
        let recordedVerdict = recorded.finish()

        // Assert
        #expect(verdicts == Array(repeating: plaintext, count: 4))
        #expect(tamperedVerdict == nil)
        #expect(log.events == ["write 40000", "write 30001", "discard"])
        #expect(Self.isMismatch(recordedVerdict))
    }

    /// The wire strings round-trip; a JWK `k` in URL-safe or standard Base64, padded or not, gives the same
    /// key; a 31-byte key, a character outside both alphabets, a 15-byte IV and a 31-byte hash are refused.
    @Test func wireStringsParseStrictlyAndRoundTrip() throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xA77_5003)
        var encryptor = try AttachmentEncryptor(using: &generator)
        _ = try encryptor.encrypt(Array("thumbnail".utf8))
        let encryption = encryptor.finish()
        let urlSafe = encryption.key.revealJWKKey()
        let standard = String(urlSafe.map { $0 == "-" ? "+" : $0 == "_" ? "/" : $0 })
        let iv = encryption.ivBase64
        let hash = encryption.sha256Base64

        // Act
        let parsed = try [urlSafe, standard, standard + "="].map { try AttachmentEncryption(jwkKey: $0, ivBase64: iv, sha256Base64: hash) }
        let refusals = [
            Self.refusal(Base64.encode(Array(repeating: 1, count: 31)), iv, hash),
            Self.refusal("*" + urlSafe.dropFirst(), iv, hash),
            Self.refusal(urlSafe, Base64.encode(Array(repeating: 0, count: 15)), hash),
            Self.refusal(urlSafe, iv, Base64.encode(Array(repeating: 0, count: 31))),
        ]

        // Assert
        #expect(parsed == Array(repeating: encryption, count: 3))
        #expect(urlSafe.count == 43)
        #expect(refusals == [.malformedKey, .malformedKey, .malformedIV, .malformedHash])
    }

    /// `bytes` cut into consecutive chunks whose sizes cycle through `sizes`.
    private static func chunks(of bytes: [UInt8], sizes: [Int]) -> [[UInt8]] {
        sequence(state: (offset: 0, turn: 0)) { state -> [UInt8]? in
            guard state.offset < bytes.count else {
                return nil
            }
            let size = sizes[state.turn % sizes.count]
            defer { state = (state.offset + size, state.turn + 1) }
            return Array(bytes[state.offset..<min(state.offset + size, bytes.count)])
        }.map { $0 }
    }

    /// The plaintext of a decryption into memory, or nil on a hash mismatch.
    private static func decrypt(_ chunks: [[UInt8]], encryption: AttachmentEncryption) throws -> [UInt8]? {
        var decryptor = AttachmentDecryptor(encryption: encryption, sink: MemoryAttachmentSink())
        try chunks.forEach { try decryptor.decrypt($0) }
        switch decryptor.finish() {
        case .hashMatches(let sink): return sink.bytes
        case .hashMismatch: return nil
        }
    }

    /// Whether a verdict is a mismatch.
    private static func isMismatch(_ verdict: AttachmentVerdict<RecordingSink>) -> Bool {
        switch verdict {
        case .hashMatches: false
        case .hashMismatch: true
        }
    }

    /// The error parsing the strings fails with, or nil when they parse.
    private static func refusal(_ key: String, _ iv: String, _ hash: String) -> AttachmentFormatError? {
        do {
            _ = try AttachmentEncryption(jwkKey: key, ivBase64: iv, sha256Base64: hash)
            return nil
        } catch {
            return error
        }
    }
}

/// What a recording sink was asked to do, kept outside the sink value so it survives the decryptor.
final class SinkLog {
    /// The calls in order.
    var events: [String] = []
}

/// A sink that only records its calls.
struct RecordingSink: AttachmentSink {
    /// Where the calls go.
    let log: SinkLog

    /// Records a write and its length.
    mutating func write(_ bytes: [UInt8]) {
        log.events.append("write \(bytes.count)")
    }

    /// Records the discard.
    mutating func discard() {
        log.events.append("discard")
    }
}
