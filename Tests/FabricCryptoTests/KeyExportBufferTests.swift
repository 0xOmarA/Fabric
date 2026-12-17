import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestTime
import Testing

struct KeyExportBufferTests {
    @Test func keyExportDecryptorBuffersAtMostOnePieceAtAnyFileSize() throws {
        var generator = SplitMix64(seed: 0xCE5)
        let session = Array(repeating: UInt8(ascii: "k"), count: 200)
        let small = try Self.export(sessions: 4, session: session, generator: &generator)
        let large = try Self.export(sessions: 40, session: session, generator: &generator)

        let smallPeak = try Self.peakBuffered(small, pieceSize: 512)
        let largePeak = try Self.peakBuffered(large, pieceSize: 512)

        let bound = 512 + 37 + 32 + 2 * session.count
        #expect(smallPeak > 0)
        #expect(smallPeak <= bound)
        #expect(largePeak <= bound)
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
