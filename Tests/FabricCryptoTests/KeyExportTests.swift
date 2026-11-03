import FabricCore
import FabricCrypto
import Testing

/// The streaming key export writer and the two-pass reader (weaker oracle: files composed in the test from
/// the spec's layout with FabricCrypto's vector-tested primitives; interoperability is
/// `keyExportsCrossBetweenFabricAndNioAndEachSideDecryptsTheSameMessages` against nio).
struct KeyExportTests {
    /// Sessions whose JSON holds brackets, commas, escaped quotes and non-ASCII text inside strings, and
    /// nested arrays, come back element for element whatever the chunk size of either pass; an export of no
    /// sessions reads as an empty array.
    @Test func writtenExportReadsBackInAnyChunkSize() throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xE4B_5001)
        let sessions = (0..<25).map { index in
            Array(#"{"room_id":"!r\#(index):x","note":"a]b,c{\"d\"}[e","chain":[["x"],[]],"n":\#(index),"t":"grüße"}"#.utf8)
        }
        let file = try Self.write(sessions, rounds: 1_000, generator: &generator)
        let empty = try Self.write([], rounds: 1_000, generator: &generator)

        // Act
        let readBack = try [1, 3, 64, 77, file.count].map { try Self.read(file, chunkSize: $0) }
        let emptyBack = try Self.read(empty, chunkSize: 5)

        // Assert
        #expect(readBack == Array(repeating: sessions, count: 5))
        #expect(emptyBack == [])
    }

    /// A composed one-line unpadded file with CRLF line ends reads; each malformed file fails with its own
    /// case: no header, no footer, text after the footer, a character outside Base64, version 2, version 0
    /// (reported as the byte itself), zero and 10,000,001 rounds, a payload shorter than header and MAC, a
    /// payload shorter than the header whose first byte is not the version (truncated, never parsed as a
    /// header), a wrong passphrase, a plaintext that is not an array, a trailing comma, and a second pass
    /// over another file.
    @Test func malformedExportsFailWithTypedErrors() throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xE4B_5002)
        let good = try ExportComposer.file(#"[{"a":1}]"#, generator: &generator)
        let crlf = Array(String(decoding: good, as: UTF8.self).split(separator: "\n").joined(separator: "\r\n").utf8) + [0x0D, 0x0A]
        let header = Array("-----BEGIN MEGOLM SESSION DATA-----\n".utf8)
        let footer = Array("-----END MEGOLM SESSION DATA-----\n".utf8)
        let cases: [[UInt8]] = [
            Array("garbage".utf8),
            Array(good.dropLast(footer.count)),
            good + Array("x".utf8),
            header + Array("AQID*AA\n".utf8) + footer,
            try ExportComposer.file(#"[]"#, version: 2, generator: &generator),
            try ExportComposer.file(#"[]"#, version: 0, generator: &generator),
            try ExportComposer.file(#"[]"#, headerRounds: 0, generator: &generator),
            try ExportComposer.file(#"[]"#, headerRounds: 10_000_001, generator: &generator),
            header + Array(Base64.encode([1] + Array(repeating: 0, count: 32) + [0, 0, 0, 10, 7, 7, 7]).utf8) + [0x0A] + footer,
            header + Array(Base64.encode([2, 0, 0, 0, 0, 0]).utf8) + [0x0A] + footer,
        ]
        let other = try ExportComposer.file(#"[{"b":2}]"#, generator: &generator)

        // Act
        let crlfRead = try Self.read(crlf, chunkSize: 11)
        let verificationErrors = cases.map { file in Self.failure { () throws(KeyExportError) in _ = try Self.verify(file, passphrase: "passphrase") } }
        let wrongPassphrase = Self.failure { () throws(KeyExportError) in _ = try Self.verify(good, passphrase: "Passphrase") }
        let readErrors = try [#"{"a":1}"#, #"[{"a":1},]"#].map { plaintext in
            let file = try ExportComposer.file(plaintext, generator: &generator)
            return Self.failure { () throws(KeyExportError) in _ = try Self.read(file, chunkSize: 9) }
        }
        let changed = Self.failure { () throws(KeyExportError) in
            var decryptor = KeyExportDecryptor(verified: try Self.verify(good, passphrase: "passphrase"))
            _ = try decryptor.decrypt(other)
            _ = try decryptor.finish()
        }

        // Assert
        #expect(crlfRead == [Array(#"{"a":1}"#.utf8)])
        #expect(
            verificationErrors == [
                .missingHeader, .malformedFooter, .malformedFooter, .invalidBase64, .unsupportedVersion(2), .unsupportedVersion(0),
                .roundsOutOfRange(0), .roundsOutOfRange(10_000_001), .truncated, .truncated,
            ])
        #expect(wrongPassphrase == .badMac)
        #expect(readErrors == [.malformedPlaintext, .malformedPlaintext])
        #expect(changed == .changedSinceVerification)
    }

    /// An element over 1 MiB is reported with its length and without its bytes, and the elements after it
    /// still arrive.
    @Test func oversizedElementIsReportedWithoutItsBytes() throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xE4B_5003)
        let long = "\"" + String(repeating: "a", count: 1_048_586) + "\""
        let file = try ExportComposer.file("[" + long + #",{"k":"v"}]"#, generator: &generator)

        // Act
        let verified = try Self.verify(file, passphrase: "passphrase")
        var decryptor = KeyExportDecryptor(verified: verified)
        let elements = try decryptor.decrypt(file) + (try decryptor.finish())

        // Assert
        #expect(elements.count == 2)
        #expect(Self.describe(elements) == ["oversized 1048588", #"session {"k":"v"}"#])
    }

    /// Writes sessions with the writer and a small round count.
    private static func write(_ sessions: [[UInt8]], rounds: Int, generator: inout SeededGenerator) throws -> [UInt8] {
        var writer = try KeyExportWriter(passphrase: Passphrase("passphrase"), rounds: rounds, using: &generator)
        let body = try sessions.flatMap { try writer.write(session: SecretBytes($0)) }
        return body + (try writer.finish())
    }

    /// The first pass over a whole file.
    private static func verify(_ file: [UInt8], passphrase: String) throws(KeyExportError) -> VerifiedKeyExport {
        var verifier = KeyExportVerifier(passphrase: Passphrase(passphrase))
        try verifier.consume(file)
        return try verifier.finish()
    }

    /// Both passes in chunks of `chunkSize`, returning the session elements' bytes.
    private static func read(_ file: [UInt8], chunkSize: Int) throws(KeyExportError) -> [[UInt8]] {
        let chunks = stride(from: 0, to: file.count, by: chunkSize).map { Array(file[$0..<min($0 + chunkSize, file.count)]) }
        var verifier = KeyExportVerifier(passphrase: Passphrase("passphrase"))
        for chunk in chunks {
            try verifier.consume(chunk)
        }
        var decryptor = KeyExportDecryptor(verified: try verifier.finish())
        var elements: [KeyExportElement] = []
        for chunk in chunks {
            elements += try decryptor.decrypt(chunk)
        }
        elements += try decryptor.finish()
        return elements.compactMap { element in
            guard case .session(let bytes) = element else {
                return nil
            }
            return bytes.revealed
        }
    }

    /// Short descriptions of elements.
    private static func describe(_ elements: [KeyExportElement]) -> [String] {
        elements.map { element in
            switch element {
            case .session(let bytes): "session " + String(decoding: bytes.revealed, as: UTF8.self)
            case .oversized(let byteCount): "oversized \(byteCount)"
            }
        }
    }

    /// The error an operation threw, or nil when it succeeded.
    private static func failure(_ operation: () throws(KeyExportError) -> Void) -> KeyExportError? {
        do {
            try operation()
            return nil
        } catch {
            return error
        }
    }
}

/// Composes key export files from the spec's layout ("Key exports") with chosen fields, for cases the
/// writer never produces: another version, out-of-range rounds, a non-array plaintext, one unwrapped
/// unpadded line.
enum ExportComposer {
    /// A file with passphrase `passphrase` and 10 PBKDF2 rounds unless the header names other rounds, in
    /// which case the keys are random (the reader refuses such a header before deriving any key).
    static func file(
        _ plaintext: String, version: UInt8 = 1, headerRounds: Int? = nil, generator: inout SeededGenerator
    ) throws -> [UInt8] {
        let salt = RandomBytes.bytes(count: 16, using: &generator)
        let random = RandomBytes.bytes(count: 16, using: &generator)
        let iv = try AESBlock(random.enumerated().map { $0.offset == 8 ? $0.element & 0x7F : $0.element })
        let derived =
            headerRounds == nil
            ? try PBKDF2.sha512(password: SecretBytes(Array("passphrase".utf8)), salt: salt, rounds: try PBKDF2Rounds(10), length: 64).revealed
            : RandomBytes.bytes(count: 64, using: &generator)
        let rounds = UInt32(truncatingIfNeeded: headerRounds ?? 10)
        let ciphertext = try AESCTR.apply(key: try AES256Key(SecretBytes(Array(derived.prefix(32)))), iv: iv, to: Array(plaintext.utf8))
        let payload = [version] + salt + iv.bytes + (0..<4).reversed().map { UInt8(truncatingIfNeeded: rounds >> (8 * UInt32($0))) } + ciphertext
        let mac = HMACSHA256.tag(key: SecretBytes(Array(derived.dropFirst(32))), message: payload)
        return Array("-----BEGIN MEGOLM SESSION DATA-----\n\(Base64.encode(payload + mac))\n-----END MEGOLM SESSION DATA-----\n".utf8)
    }
}
