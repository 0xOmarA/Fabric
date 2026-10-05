import CryptoKit
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Key export files between Fabric and matrix-nio's exporter and importer (EI 4.1 level L1).
@Suite(.serialized, .scratchDirectory) struct KeyExportInteropTests {
    /// 100,000 sessions each way. nio imports Fabric's streamed export (500,000 PBKDF2 rounds, wrapped and
    /// padded Base64) and holds exactly Fabric's sessions; Fabric's two-pass streaming import of nio's export
    /// (one unwrapped line, unpadded) yields exactly nio's sessions, each a valid Megolm export whose session
    /// ID matches; a wrong passphrase and an altered byte are refused before any session is read.
    @Test func export100kSessionsImportIntoFabricAndNio() async throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xE4B_0001)
        let scratch = try TestScratch.newFolder(named: "ei")
        let sessionCount = 100_000
        let senderKey = try Curve25519PrivateKey.generate(using: &generator).publicKey.base64
        let claimedKey = try Ed25519PrivateKey.generate(using: &generator).publicKey.base64
        let sessions = try (0..<sessionCount).map { index in
            let outbound = try Megolm.newOutbound(using: &generator)
            return ExportedSession(
                roomId: "!room\(index % 50):fabric.test", sessionId: outbound.sessionId.value,
                sessionKey: try Megolm.export(Megolm.inbound(fromOutbound: outbound), at: outbound.nextIndex).base64.revealed.text,
                senderKey: senderKey, claimedKey: claimedKey)
        }
        let fabricFile = scratch.appending(path: "fabric-export.txt")
        let nioFile = scratch.appending(path: "nio-export.txt")
        let passphrase = Passphrase("export passphrase 42")

        // Act
        try Self.writeExport(sessions, to: fabricFile, passphrase: passphrase)
        let nio = try await EIPeer.with(.nio) { nio in
            let imported = try await nio.send(
                "import_keys", ["path": .string(fabricFile.path(percentEncoded: false)), "passphrase": "export passphrase 42"], timeout: .seconds(900))
            let exported = try await nio.send(
                "export_keys",
                [
                    "path": .string(nioFile.path(percentEncoded: false)), "passphrase": "export passphrase 42", "count": .number(JSONNumber(sessionCount)),
                    "rooms": 50, "rounds": 10_000,
                ],
                timeout: .seconds(900))
            return NioObservation(
                importedCount: Int(try imported.member("count").int64()), importedDigest: try imported.member("digest").string(),
                exportedCount: Int(try exported.member("count").int64()), exportedDigest: try exported.member("digest").string())
        }
        let fabricImport = try Self.importExport(nioFile, passphrase: passphrase)
        let wrongPassphrase = Self.verificationFailure(nioFile, passphrase: Passphrase("export passphrase 43"))
        let altered = try Self.alteredCopy(of: nioFile, into: scratch.appending(path: "altered.txt"))
        let alteredFailure = Self.verificationFailure(altered, passphrase: passphrase)
        let fabricText = try String(contentsOf: fabricFile, encoding: .utf8)

        // Assert
        #expect(nio.importedCount == sessionCount)
        #expect(nio.importedDigest == ExportedSession.digest(sessions.map(\.line)))
        #expect(fabricImport.lines.count == sessionCount)
        #expect(fabricImport.idMismatches == 0)
        #expect(nio.exportedCount == sessionCount)
        #expect(ExportedSession.digest(fabricImport.lines) == nio.exportedDigest)
        #expect(wrongPassphrase == .badMac)
        #expect(alteredFailure == .badMac)
        #expect(fabricText.hasPrefix("-----BEGIN MEGOLM SESSION DATA-----\n"))
        #expect(fabricText.hasSuffix("\n-----END MEGOLM SESSION DATA-----\n"))
        #expect(fabricText.split(separator: "\n").dropFirst().dropLast(2).allSatisfy { $0.count == 76 })
    }

    /// One session as a key export carries it.
    private struct ExportedSession: Sendable {
        /// `room_id`.
        let roomId: String
        /// `session_id`.
        let sessionId: String
        /// `session_key`: the unpadded Base64 export at the first known index.
        let sessionKey: String
        /// `sender_key`.
        let senderKey: String
        /// `sender_claimed_keys.ed25519`.
        let claimedKey: String

        /// The comparable line the nio peer builds for each session.
        var line: String {
            [roomId, sessionId, sessionKey, senderKey, claimedKey].joined(separator: "|")
        }

        /// The `ExportedSessionData` object.
        var json: JSONValue {
            [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(roomId), "session_id": .string(sessionId),
                "session_key": .string(sessionKey), "sender_key": .string(senderKey), "sender_claimed_keys": ["ed25519": .string(claimedKey)],
                "forwarding_curve25519_key_chain": [],
            ]
        }

        /// The nio peer's digest: SHA-256 over the sorted lines joined by line breaks, in hexadecimal.
        static func digest(_ lines: [String]) -> String {
            SHA256.hash(data: Data(lines.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined(separator: "\n").utf8))
                .map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        }
    }

    /// What nio reported.
    private struct NioObservation: Sendable {
        /// Sessions nio imported from Fabric's file.
        let importedCount: Int
        /// Their digest.
        let importedDigest: String
        /// Sessions nio exported.
        let exportedCount: Int
        /// Their digest.
        let exportedDigest: String
    }

    /// What Fabric's import produced.
    private struct FabricImport: Sendable {
        /// One line per imported session, the key re-exported by Fabric at its first known index.
        let lines: [String]
        /// Sessions whose `session_id` differs from the key's own ID.
        let idMismatches: Int
    }

    /// Streams the sessions through `KeyExportWriter` into a file, a thousand at a time.
    private static func writeExport(_ sessions: [ExportedSession], to url: URL, passphrase: Passphrase) throws {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var writer = try KeyExportWriter(passphrase: passphrase)
        for page in stride(from: 0, to: sessions.count, by: 1_000) {
            let text = try sessions[page..<min(page + 1_000, sessions.count)].flatMap { session in
                try writer.write(session: SecretBytes(session.json.encoded()))
            }
            try handle.write(contentsOf: text)
        }
        try handle.write(contentsOf: try writer.finish())
    }

    /// Fabric's two-pass import in 64 KiB chunks: verify, then decrypt, decode and re-export every session.
    private static func importExport(_ url: URL, passphrase: Passphrase) throws -> FabricImport {
        let chunks = try Self.chunks(of: url)
        var verifier = KeyExportVerifier(passphrase: passphrase)
        try chunks.forEach { try verifier.consume($0) }
        var decryptor = KeyExportDecryptor(verified: try verifier.finish())
        let elements = try chunks.flatMap { try decryptor.decrypt($0) } + (try decryptor.finish())
        let decoded = try elements.map { element -> (line: String, matches: Bool) in
            guard case .session(let bytes) = element else {
                throw CocoaError(.coderInvalidValue)
            }
            let root = try JSONDocument.parse(bytes.revealed).root
            let inbound = try Megolm.inbound(importing: try MegolmExportedKey(base64: try root.member("session_key").string()))
            let reexported = try Megolm.export(inbound, at: inbound.firstKnownIndex).base64.revealed.text
            let sessionId = try root.member("session_id").string()
            let line = [
                try root.member("room_id").string(), sessionId, reexported, try root.member("sender_key").string(),
                try root.member("sender_claimed_keys").member("ed25519").string(),
            ].joined(separator: "|")
            return (line, sessionId == inbound.sessionId.value)
        }
        return FabricImport(lines: decoded.map(\.line), idMismatches: decoded.filter { !$0.matches }.count)
    }

    /// The error the first pass ends with, or nil when it verifies.
    private static func verificationFailure(_ url: URL, passphrase: Passphrase) -> KeyExportError? {
        do {
            var verifier = KeyExportVerifier(passphrase: passphrase)
            for chunk in try Self.chunks(of: url) {
                try verifier.consume(chunk)
            }
            _ = try verifier.finish()
            return nil
        } catch let error as KeyExportError {
            return error
        } catch {
            return nil
        }
    }

    /// A copy with the Base64 character in the middle of the file replaced by another.
    private static func alteredCopy(of url: URL, into target: URL) throws -> URL {
        var bytes = Array(try Data(contentsOf: url))
        let middle = bytes.count / 2
        bytes[middle] = bytes[middle] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        try Data(bytes).write(to: target)
        return target
    }

    /// The file in 64 KiB chunks.
    private static func chunks(of url: URL) throws -> [[UInt8]] {
        let source = try FileByteSource(url: url)
        return try stride(from: 0, to: source.byteCount, by: 65_536).map { try source.read($0..<min($0 + 65_536, source.byteCount)) }
    }
}

extension Array where Element == UInt8 {
    /// The bytes as UTF-8 text.
    fileprivate var text: String { String(decoding: self, as: UTF8.self) }
}
