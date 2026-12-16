import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Encrypted attachments between Fabric and matrix-nio's `encrypt_attachment`/`decrypt_attachment`
/// (EI 4.1 level L1).
@Suite(.serialized, .scratchDirectory) struct AttachmentInteropTests {
    /// Files from empty to just over three of Fabric's 65,537-byte encryption chunks: nio decrypts every file Fabric
    /// streams through `AttachmentCipher`, and Fabric decrypts every file nio encrypts, both in chunk sizes that split
    /// AES blocks, so the two larger files cross several chunk boundaries; a flipped
    /// ciphertext byte is refused by both, and Fabric discards the plaintext it had written; a received IV
    /// whose 64-bit counter half wraps decrypts as nio's counter does; every Fabric IV has a zero counter
    /// half, and no two encryptions share key or IV.
    @Test func attachmentsInteropBothDirections() async throws {
        // Arrange
        var generator = SplitMix64(seed: 0xA77_0001)
        let scratch = try TestScratch.newFolder(named: "ei")
        let sizes = [0, 1, 15, 16, 17, 65_539, 196_621]
        let originals = try sizes.enumerated().map { index, size in
            let url = scratch.appending(path: "plain-\(index)")
            try Data(RandomBytes.bytes(count: size, using: &generator)).write(to: url)
            return url
        }
        let wrapKey = RandomBytes.bytes(count: 32, using: &generator)
        let wrapIV = RandomBytes.bytes(count: 8, using: &generator) + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE]

        // Act
        let fabricFiles = try originals.enumerated().map { index, url in
            var sink = try FileAttachmentSink(url: scratch.appending(path: "fabric-\(index).bin"))
            let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: url), into: &sink, chunkSize: 65_537)
            return EncryptedTestFile(url: sink.url, encryption: encryption)
        }
        let observed = try await EIPeer.with(.nio) { nio in
            try await Self.observe(nio, scratch: scratch, originals: originals, fabricFiles: fabricFiles, wrapKey: wrapKey, wrapIV: wrapIV)
        }
        let fabricDecryptsNio = try observed.nioFiles.map { file in
            try Self.decrypt(file, chunkSize: 4_099)
        }
        let tamperedVerdict = try Self.decrypt(observed.tamperedNioFile, chunkSize: 1_000)
        let wrapPlain = try Self.decrypt(observed.wrapFile, chunkSize: 7)

        // Assert
        let plaintexts = try originals.map { Array(try Data(contentsOf: $0)) }
        #expect(observed.nioDecryptsFabric == plaintexts.map { Decision.accepted($0) })
        #expect(fabricDecryptsNio == plaintexts.map { Decision.accepted($0) })
        #expect(observed.nioRefusesTampered)
        #expect(tamperedVerdict == .refused)
        #expect(observed.tamperedSinkLength == 0)
        #expect(wrapPlain == .accepted(plaintexts[4] + plaintexts[5].prefix(83)))
        #expect(observed.nioDecryptsWrap == wrapPlain)
        #expect(fabricFiles.allSatisfy { $0.encryption.iv.bytes.suffix(8) == Array(repeating: 0, count: 8) })
        #expect(Set(fabricFiles.map(\.encryption.ivBase64)).count == sizes.count)
        #expect(Set(fabricFiles.map { $0.encryption.key.revealJWKKey() }).count == sizes.count)
        #expect(fabricFiles.allSatisfy { !$0.encryption.key.revealJWKKey().contains(where: { "+/=".contains($0) }) })
    }

    /// A ciphertext file with what opens it.
    private struct EncryptedTestFile: Sendable {
        /// The ciphertext.
        let url: URL
        /// Key, IV and hash.
        let encryption: AttachmentEncryption
    }

    /// What the nio side observed.
    private struct Observation: Sendable {
        /// nio's decryption of Fabric's files.
        let nioDecryptsFabric: [Decision]
        /// nio's encryptions of the originals.
        let nioFiles: [EncryptedTestFile]
        /// Whether nio refused Fabric's first non-empty file with one byte flipped.
        let nioRefusesTampered: Bool
        /// nio's largest file with one byte flipped.
        let tamperedNioFile: EncryptedTestFile
        /// The plaintext length left in Fabric's sink after the tampered file (zero once discarded).
        let tamperedSinkLength: Int
        /// The file encrypted with the wrapping IV.
        let wrapFile: EncryptedTestFile
        /// nio's decryption of it.
        let nioDecryptsWrap: Decision
    }

    /// Runs the nio half.
    private static func observe(
        _ nio: EIPeer, scratch: URL, originals: [URL], fabricFiles: [EncryptedTestFile], wrapKey: [UInt8], wrapIV: [UInt8]
    ) async throws -> Observation {
        let path: (URL) -> JSONValue = { .string($0.path(percentEncoded: false)) }
        let nioDecryptsFabric = try await Array(fabricFiles.enumerated()).asyncMap { index, file in
            try await Self.nioDecrypt(nio, file, output: scratch.appending(path: "nio-plain-\(index)"))
        }
        let nioFiles = try await Array(originals.enumerated()).asyncMap { index, url in
            let target = scratch.appending(path: "nio-\(index).bin")
            let info = try await nio.send("encrypt_attachment", ["plaintext_path": path(url), "ciphertext_path": path(target)])
            return EncryptedTestFile(
                url: target,
                encryption: try AttachmentEncryption(
                    jwkKey: try info.member("key").string(), ivBase64: try info.member("iv").string(), sha256Base64: try info.member("sha256").string()))
        }
        let tamperedFabric = try Self.flipped(fabricFiles[1], at: 0, into: scratch.appending(path: "fabric-tampered.bin"))
        let nioRefusesTampered = try await Self.nioDecrypt(nio, tamperedFabric, output: scratch.appending(path: "nio-tampered")) == .refused
        let tamperedNio = try Self.flipped(nioFiles[6], at: 150_000, into: scratch.appending(path: "nio-tampered.bin"))
        var sink = MemoryAttachmentSink()
        var decryptor = AttachmentDecryptor(encryption: tamperedNio.encryption, sink: sink)
        try decryptor.decrypt(Array(try Data(contentsOf: tamperedNio.url)))
        if case .hashMatches(let kept) = decryptor.finish() {
            sink = kept
        }
        let wrapPlaintext = scratch.appending(path: "wrap-plain")
        try (Data(try Data(contentsOf: originals[4])) + Data(try Data(contentsOf: originals[5]).prefix(83))).write(to: wrapPlaintext)
        let wrapTarget = scratch.appending(path: "wrap.bin")
        let wrapInfo = try await nio.send(
            "encrypt_attachment_with_iv",
            ["key": .string(Base64.encode(wrapKey)), "iv": .string(Base64.encode(wrapIV)), "plaintext_path": path(wrapPlaintext), "ciphertext_path": path(wrapTarget)])
        let wrapFile = EncryptedTestFile(
            url: wrapTarget,
            encryption: try AttachmentEncryption(
                jwkKey: Base64.encode(wrapKey), ivBase64: Base64.encode(wrapIV), sha256Base64: try wrapInfo.member("sha256").string()))
        let nioDecryptsWrap = try await Self.nioDecrypt(nio, wrapFile, output: scratch.appending(path: "wrap-nio-plain"))
        return Observation(
            nioDecryptsFabric: nioDecryptsFabric, nioFiles: nioFiles, nioRefusesTampered: nioRefusesTampered, tamperedNioFile: tamperedNio,
            tamperedSinkLength: sink.bytes.count, wrapFile: wrapFile, nioDecryptsWrap: nioDecryptsWrap)
    }

    /// nio's decision on a file, with the plaintext it produced.
    private static func nioDecrypt(_ nio: EIPeer, _ file: EncryptedTestFile, output: URL) async throws -> Decision {
        let result = try await nio.send(
            "decrypt_attachment",
            [
                "ciphertext_path": .string(file.url.path(percentEncoded: false)), "plaintext_path": .string(output.path(percentEncoded: false)),
                "key": .string(file.encryption.key.revealJWKKey()), "iv": .string(file.encryption.ivBase64),
                "sha256": .string(file.encryption.sha256Base64),
            ])
        guard try result.accepted() else {
            return .refused
        }
        return .accepted(Array(try Data(contentsOf: output)))
    }

    /// Fabric's decision on a file, decrypted from disk in chunks of `chunkSize` into memory.
    private static func decrypt(_ file: EncryptedTestFile, chunkSize: Int) throws -> Decision {
        switch try AttachmentCipher.decrypt(
            source: try FileByteSource(url: file.url), encryption: file.encryption, into: MemoryAttachmentSink(), chunkSize: chunkSize)
        {
        case .hashMatches(let sink): .accepted(sink.bytes)
        case .hashMismatch: .refused
        }
    }

    /// A copy of a ciphertext file with the byte at `offset` flipped.
    private static func flipped(_ file: EncryptedTestFile, at offset: Int, into url: URL) throws -> EncryptedTestFile {
        var bytes = Array(try Data(contentsOf: file.url))
        bytes[offset] ^= 0x01
        try Data(bytes).write(to: url)
        return EncryptedTestFile(url: url, encryption: file.encryption)
    }
}

/// A sink that writes to a file and deletes it on `discard()`, the shape of FabricMedia's staging sink.
struct FileAttachmentSink: AttachmentSink {
    /// The file.
    let url: URL
    /// The open handle.
    private let handle: FileHandle

    /// Creates the file.
    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        self.url = url
        handle = try FileHandle(forWritingTo: url)
    }

    /// Appends bytes.
    mutating func write(_ bytes: [UInt8]) throws(CocoaError) {
        do {
            try handle.write(contentsOf: bytes)
        } catch {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Closes and deletes the file.
    mutating func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}
