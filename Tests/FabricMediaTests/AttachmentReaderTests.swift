import FabricCore
import FabricCrypto
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Plaintext of cached attachments (ES 1.5.6, EI 1.29): exposed only after the hash matched.
@Suite(.scratchDirectory) struct AttachmentReaderTests {
    /// A small encrypted image is decrypted into memory for decoding, a file opened by another framework into
    /// a `0600` temporary file that closing deletes.
    @Test func encryptedAttachmentDecryptsToMemoryForDecodeAndToPrivateFileForOpening() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let plaintext = Data((0..<3_000).map { UInt8(truncatingIfNeeded: $0 * 13) })
        let fixture = try encryptAttachment(plaintext)
        let media = try cached(fixture.ciphertext, encryption: fixture.encryption, in: scratch)
        let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 7)

        // Act
        let forDecode = try await AttachmentReader.plaintext(of: media, use: .decodeImage, area: area)
        let forOpening = try await AttachmentReader.plaintext(of: media, use: .openFile, area: area)
        guard case .temporary(let file) = forOpening else {
            Issue.record("expected a temporary file, got \(forOpening)")
            return
        }
        let permissions = try FileManager.default.attributesOfItem(atPath: file.url.path(percentEncoded: false))[.posixPermissions] as? Int
        let opened = try Data(contentsOf: file.url)
        forOpening.close()

        // Assert
        #expect(forDecode == .memory(plaintext))
        #expect(opened == plaintext)
        #expect(permissions == 0o600)
        #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))
    }

    /// Ciphertext altered after the event's hash was taken never yields plaintext: both uses fail with a hash
    /// mismatch and no temporary file remains.
    @Test func alteredCiphertextNeverYieldsPlaintext() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let fixture = try encryptAttachment(Data(repeating: 0x41, count: 4_096))
        var altered = fixture.ciphertext
        altered[altered.startIndex + 100] ^= 0x80
        let media = try cached(altered, encryption: fixture.encryption, in: scratch)
        let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 7)

        // Act
        let decode = await Result { () async throws(MediaFailure) in try await AttachmentReader.plaintext(of: media, use: .decodeImage, area: area) }
        let open = await Result { () async throws(MediaFailure) in try await AttachmentReader.plaintext(of: media, use: .openFile, area: area) }
        let check = try await AttachmentReader.check(ciphertext: media.file.url, against: fixture.encryption)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? []

        // Assert
        #expect(throws: MediaFailure.hashMismatch) { try decode.get() }
        #expect(throws: MediaFailure.hashMismatch) { try open.get() }
        #expect(check == .mismatch)
        #expect(leftovers.isEmpty)
    }

    /// The launch sweep deletes the temporary folders of processes that no longer run and keeps this one's.
    @Test func launchSweepDeletesTemporaryFoldersOfEndedProcesses() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let root = scratch.appending(path: "tmp")
        let mine = TemporaryPlaintextArea(root: root, processID: ProcessInfo.processInfo.processIdentifier)
        let ended = TemporaryPlaintextArea(root: root, processID: Int32.max - 1)
        let kept = try mine.create()
        _ = try ended.create()

        // Act
        let removed = mine.sweepStale()

        // Assert
        #expect(removed == 1)
        #expect(FileManager.default.fileExists(atPath: kept.url.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: ended.directory.path(percentEncoded: false)))
    }

    /// Writes `ciphertext` as a cached encrypted original.
    private func cached(_ ciphertext: Data, encryption: AttachmentEncryption, in scratch: URL) throws -> CachedMedia {
        let cache = DiskMediaCache(directory: scratch.appending(path: "media"))
        let key = try MediaResourceKey(
            source: .encrypted(EncryptedFileRef(uri: try RepositoryHarness.uri("reader"), encryption: encryption)), variant: .original)
        let url = cache.file(for: key.digest)
        try FileManager.default.createDirectory(at: cache.directory, withIntermediateDirectories: true)
        try ciphertext.write(to: url)
        return CachedMedia(key: key, file: CachedFile(url: url, bytes: Int64(ciphertext.count), content: .ciphertext))
    }
}
