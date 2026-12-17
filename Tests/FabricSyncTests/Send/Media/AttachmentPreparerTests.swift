import CryptoKit
import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricProtocol
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import ImageIO
import Synchronization
import Testing

/// Preparing a send in the core the interface and agent access share (ES 1.5.7, AA 7.7, CR-W12-60): ciphertext-only
/// staging under random names (R2-NOTIFICATIONS-17), GPS-free images, byte-exact animations, thumbnails and the upload
/// limit. These are FabricMediaTests' `MediaPreparerTests` image and file cases in the preparation's new home, with the
/// agent's staged sources and budget added.
@Suite(.scratchDirectory) struct AttachmentPreparerTests {
    /// Unit part of R2-NOTIFICATIONS-17: a file and an image carrying a marker are staged only as ciphertext. `staging/`
    /// then holds exactly the staged files, each named by 32 random hexadecimal digits that differ between two
    /// preparations of the same file and are not the content's hash; no staged byte sequence contains the marker; no
    /// other file appears beside the inputs (the GPS-free rewrite goes straight into ciphertext); and the attachment's key
    /// opens the ciphertext to exactly the plaintext (the GPS-free image keeps its comment).
    @Test func preparedMediaIsStagedAsCiphertextWithRandomName() async throws {
        let scratch = try TestScratch.newFolder(named: "media")
        let marker = "FABRIC-PLAINTEXT-MARKER-7f3a"
        let document = scratch.appending(path: "notes.txt")
        try Data(String(repeating: marker + "\n", count: 500).utf8).write(to: document)
        let photo = scratch.appending(path: "photo.jpg")
        try PhotoFixtures.jpeg(width: 1_600, height: 1_200, location: .at(latitude: 51.5, longitude: 0.12), comment: marker).write(to: photo)
        let staging = AccountFolder(["staging"], in: scratch.appending(path: "accounts/k"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        let first = try await preparer.prepareFile(document, name: "notes.txt")
        let second = try await preparer.prepareFile(document, name: "notes.txt")
        let image = try await Self.image(preparer.prepare(photo, name: "photo.jpg"))
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false)).sorted()
        let staged = try names.map { try Data(contentsOf: staging.url.appending(path: $0)) }
        let opened = try Self.decrypt(first.content, in: staging)
        let openedImage = try Self.decrypt(image.content, in: staging)
        let everything = Self.files(under: scratch)

        guard case .staged(let thumbnail, _) = image.thumbnail else {
            Issue.record("expected a staged thumbnail, got \(image.thumbnail)")
            return
        }
        let planned = [first.content, second.content, image.content, thumbnail].map(\.name)
        #expect(names == planned.sorted())
        #expect(names.allSatisfy { $0.count == 32 && $0.allSatisfy { "0123456789abcdef".contains($0) } })
        #expect(first.content.name != second.content.name)
        let contentHashes = try [Data(contentsOf: document)] + staged
        #expect(contentHashes.allSatisfy { data in names.allSatisfy { !SHA256.hash(data: data).description.contains($0) } })
        #expect(staged.allSatisfy { $0.range(of: Data(marker.utf8)) == nil })
        #expect(opened == (try Data(contentsOf: document)))
        #expect(openedImage.range(of: Data(marker.utf8)) != nil)
        #expect(PhotoFixtures.location(in: openedImage) == .none)
        #expect(everything == Set(["notes.txt", "photo.jpg"] + names.map { "accounts/k/staging/\($0)" }))
        #expect(first.kind == .file)
        #expect(first.mimeType.essence == "text/plain")
        #expect(first.name == SafeFileName(untrusted: "notes.txt", sniffedExtension: .unknown))
    }

    /// A still photo is an image with its post-orientation size, a JPEG thumbnail within 800 × 600 that has its own key,
    /// and an exact plaintext size.
    @Test func stillPhotoGetsOrientedGeometryAndSeparatelyKeyedThumbnail() async throws {
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "portrait.jpg")
        try PhotoFixtures.jpeg(width: 2_000, height: 1_000, orientation: 6).write(to: photo)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .known(MediaConfig(uploadSize: 50 << 20)))

        let previews = Mutex<[FixtureSize]>([])

        let prepared = try await Self.image(preparer.prepare(photo, name: "portrait.jpg") { image in
            previews.withLock { $0.append(FixtureSize(width: image.width, height: image.height)) }
        })

        #expect(prepared.kind == .image)
        #expect(prepared.mimeType.essence == "image/jpeg")
        #expect(prepared.geometry == .pixels(try PixelSize(width: 1_000, height: 2_000)))
        #expect(prepared.size.value == prepared.content.size)
        guard case .staged(let thumbnail, let size) = prepared.thumbnail else {
            Issue.record("expected a thumbnail, got \(prepared.thumbnail)")
            return
        }
        #expect(size == (try PixelSize(width: 300, height: 600)))
        #expect(previews.withLock { $0 } == [FixtureSize(width: 300, height: 600)])
        #expect(thumbnail.encryption.key != prepared.content.encryption.key)
        #expect(PhotoFixtures.pixelSize(of: try Self.decrypt(thumbnail, in: staging)) == FixtureSize(width: 300, height: 600))
    }

    /// An animated GIF is sent byte for byte (MEDIA-11).
    @Test func animatedImageIsStagedByteIdentical() async throws {
        let scratch = try TestScratch.newFolder(named: "media")
        let gif = PhotoFixtures.gif(frames: 4, width: 50, height: 50)
        let source = scratch.appending(path: "loop.gif")
        try gif.write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        let prepared = try await Self.image(preparer.prepare(source, name: "loop.gif"))

        #expect(prepared.kind == .image)
        #expect(prepared.mimeType.essence == "image/gif")
        #expect(try Self.decrypt(prepared.content, in: staging) == gif)
    }

    /// A file above the server's upload limit is refused before anything is staged.
    @Test func fileAboveUploadLimitIsRefusedBeforeStaging() async throws {
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "big.bin")
        try Data(count: 2_048).write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .known(MediaConfig(uploadSize: 1_024)))

        let result = await Result { () async throws(AttachmentPreparationFailure) in
            try await preparer.prepare(source, name: "big.bin")
        }

        #expect(throws: AttachmentPreparationFailure.tooLarge(limit: 1_024)) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: staging.url.path(percentEncoded: false)))
    }

    /// A photo within the upload limit whose GPS-free rewrite (which adds an XMP packet) exceeds it is refused, and the
    /// failed preparation leaves no ciphertext in `staging/` and no other file behind.
    @Test func failedPreparationLeavesStagingEmpty() async throws {
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "photo.jpg")
        try PhotoFixtures.jpeg(width: 1_600, height: 1_200, location: .at(latitude: 51.5, longitude: 0.12)).write(to: photo)
        let limit = Int64(try Data(contentsOf: photo).count)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .known(MediaConfig(uploadSize: limit)))

        let result = await Result { () async throws(AttachmentPreparationFailure) in
            try await preparer.prepare(photo, name: "photo.jpg")
        }

        #expect(throws: AttachmentPreparationFailure.tooLarge(limit: limit)) { try result.get() }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false))) ?? [] == [])
        #expect(Self.files(under: scratch) == ["photo.jpg"])
    }

    /// A preparation for an account whose directory is gone (the logout journal's wipe retired it while the user chose
    /// the file) fails as an I/O failure and creates neither the account directory nor `staging/` (EI 1.11).
    @Test func preparationForARetiredAccountDirectoryFailsAndCreatesNothing() async throws {
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "notes.txt")
        try Data(String(repeating: "notes\n", count: 50).utf8).write(to: source)
        let accounts = scratch.appending(path: "accounts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: false)
        let directory = accounts.appending(path: "k", directoryHint: .isDirectory)
        let preparer = AttachmentPreparer(staging: AccountFolder(["staging"], in: directory), mediaConfig: .unknown(.notYetLoaded))

        let result = await Result { () async throws(AttachmentPreparationFailure) in
            try await preparer.prepareFile(source, name: "notes.txt")
        }

        #expect(throws: AttachmentPreparationFailure.io) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    private static func image(_ preparation: ImagePreparation) throws -> PreparedAttachment {
        guard case .prepared(let prepared) = preparation else {
            throw PreparationExpectation.notAnImage
        }
        return prepared
    }

    static func decrypt(_ upload: StagedUpload, in staging: AccountFolder) throws -> Data {
        let verdict = try AttachmentCipher.decrypt(
            source: MemoryByteSource(data: try Data(contentsOf: upload.url(in: staging.url))), encryption: upload.encryption,
            into: MemoryAttachmentSink())
        guard case .hashMatches(let sink) = verdict else {
            throw PreparationExpectation.hashMismatch
        }
        return Data(sink.bytes)
    }

    /// Every regular file under `folder`, as paths relative to it.
    static func files(under folder: URL) -> Set<String> {
        let root = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        let urls = (enumerator?.allObjects ?? []).compactMap { $0 as? URL }
        return Set(
            urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .map { String($0.resolvingSymlinksInPath().path(percentEncoded: false).dropFirst(root.count)).trimmingPrefix("/") }
                .map(String.init))
    }
}

/// Why a preparation test could not read its result.
enum PreparationExpectation: Error {
    /// The core read no image.
    case notAnImage
    /// Staged ciphertext did not open.
    case hashMismatch
}
