import CryptoKit
import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Preparing a send (ES 1.5.7): ciphertext-only staging under random names (R2-NOTIFICATIONS-17), GPS-free
/// images, byte-exact animations, thumbnails and the upload limit.
@Suite(.scratchDirectory) struct MediaPreparerTests {
    /// Unit part of R2-NOTIFICATIONS-17: a file and an image carrying a marker are staged only as ciphertext.
    /// `staging/` then holds exactly the staged files, each named by 32 random hexadecimal digits that differ
    /// between two preparations of the same file and are not the content's hash; no staged byte sequence
    /// contains the marker; the temporary plaintext area is empty; and the plan's key opens the ciphertext to
    /// exactly the plaintext (the GPS-free image keeps its comment).
    @Test func preparedMediaIsStagedAsCiphertextWithRandomName() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let marker = "FABRIC-PLAINTEXT-MARKER-7f3a"
        let document = scratch.appending(path: "notes.txt")
        try Data(String(repeating: marker + "\n", count: 500).utf8).write(to: document)
        let photo = scratch.appending(path: "photo.jpg")
        try ImageFixtures.jpeg(width: 900, height: 600, location: .at(latitude: 51.5, longitude: 0.12), comment: marker).write(to: photo)
        let staging = AccountFolder(["staging"], in: scratch.appending(path: "accounts/k"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 9)
        let preparer = MediaPreparer(staging: staging, temporary: area, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let first = try await preparer.prepare(document, name: "notes.txt")
        let second = try await preparer.prepare(document, name: "notes.txt")
        let image = try await preparer.prepare(photo, name: "photo.jpg")
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false)).sorted()
        let staged = try names.map { try Data(contentsOf: staging.url.appending(path: $0)) }
        let opened = try decrypt(first.content)
        let openedImage = try decrypt(image.content)

        // Assert
        guard case .staged(let thumbnail, _) = image.thumbnail else {
            Issue.record("expected a staged thumbnail, got \(image.thumbnail)")
            return
        }
        let planned = [first.content, second.content, image.content, thumbnail].map { $0.file.url.lastPathComponent }
        #expect(names == planned.sorted())
        #expect(names.allSatisfy { $0.count == 32 && $0.allSatisfy { "0123456789abcdef".contains($0) } })
        #expect(first.content.file.url.lastPathComponent != second.content.file.url.lastPathComponent)
        let contentHashes = try [Data(contentsOf: document)] + staged
        #expect(contentHashes.allSatisfy { data in names.allSatisfy { !SHA256.hash(data: data).description.contains($0) } })
        #expect(staged.allSatisfy { $0.range(of: Data(marker.utf8)) == nil })
        #expect(opened == (try Data(contentsOf: document)))
        #expect(openedImage.range(of: Data(marker.utf8)) != nil)
        #expect(ImageFixtures.location(in: openedImage) == .none)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? [] == [])
        #expect(first.kind == .file)
        #expect(first.mimeType.essence == "text/plain")
        #expect(first.name == SafeFileName(untrusted: "notes.txt", sniffedExtension: .unknown))
    }

    /// A still photo is an image with its post-orientation size, a JPEG thumbnail within 800 × 600 that has its
    /// own key, and an exact plaintext size: a 1000 × 500 photo tagged "rotate 90°" is 500 × 1000, taller than the
    /// box, so its thumbnail is scaled to 300 × 600.
    @Test func stillPhotoGetsOrientedGeometryAndSeparatelyKeyedThumbnail() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "portrait.jpg")
        try ImageFixtures.jpeg(width: 1_000, height: 500, orientation: 6).write(to: photo)
        let preparer = MediaPreparer(
            staging: AccountFolder(["staging"], in: scratch), temporary: TemporaryPlaintextArea(root: scratch, processID: 3),
            mediaConfig: .known(MediaConfig(uploadSize: 50 << 20)))

        // Act
        let plan = try await preparer.prepare(photo, name: "portrait.jpg")

        // Assert
        #expect(plan.kind == .image)
        #expect(plan.mimeType.essence == "image/jpeg")
        #expect(plan.geometry == .pixels(try PixelSize(width: 500, height: 1_000)))
        #expect(plan.size.value == Int64(plan.content.file.byteCount))
        guard case .staged(let thumbnail, let size) = plan.thumbnail else {
            Issue.record("expected a thumbnail, got \(plan.thumbnail)")
            return
        }
        #expect(size == (try PixelSize(width: 300, height: 600)))
        #expect(thumbnail.encryption.key != plan.content.encryption.key)
        #expect(ImageFixtures.pixelSize(of: try decrypt(thumbnail)) == FixtureSize(width: 300, height: 600))
    }

    /// An animated GIF is sent byte for byte (MEDIA-11).
    @Test func animatedImageIsStagedByteIdentical() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let gif = ImageFixtures.gif(frames: 4, width: 50, height: 50)
        let source = scratch.appending(path: "loop.gif")
        try gif.write(to: source)
        let preparer = MediaPreparer(
            staging: AccountFolder(["staging"], in: scratch), temporary: TemporaryPlaintextArea(root: scratch, processID: 3),
            mediaConfig: .unknown(.notYetLoaded))

        // Act
        let plan = try await preparer.prepare(source, name: "loop.gif")

        // Assert
        #expect(plan.kind == .image)
        #expect(plan.mimeType.essence == "image/gif")
        #expect(try decrypt(plan.content) == gif)
    }

    /// A file above the server's upload limit is refused before anything is staged.
    @Test func fileAboveUploadLimitIsRefusedBeforeStaging() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "big.bin")
        try Data(count: 2_048).write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = MediaPreparer(
            staging: staging, temporary: TemporaryPlaintextArea(root: scratch, processID: 3),
            mediaConfig: .known(MediaConfig(uploadSize: 1_024)))

        // Act
        let result = await Result { () async throws(MediaPreparationFailure) in try await preparer.prepare(source, name: "big.bin") }

        // Assert
        #expect(throws: MediaPreparationFailure.tooLarge(limit: 1_024)) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: staging.url.path(percentEncoded: false)))
    }

    /// A photo within the upload limit whose GPS-free rewrite (which adds an XMP packet) exceeds it is refused,
    /// and the failed preparation leaves no ciphertext in `staging/` and no plaintext in the temporary area.
    @Test func failedPreparationLeavesStagingEmpty() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "photo.jpg")
        try ImageFixtures.jpeg(width: 400, height: 300, location: .at(latitude: 51.5, longitude: 0.12)).write(to: photo)
        let limit = Int64(try Data(contentsOf: photo).count)
        let staging = AccountFolder(["staging"], in: scratch)
        let area = TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 3)
        let preparer = MediaPreparer(staging: staging, temporary: area, mediaConfig: .known(MediaConfig(uploadSize: limit)))

        // Act
        let result = await Result { () async throws(MediaPreparationFailure) in try await preparer.prepare(photo, name: "photo.jpg") }

        // Assert
        #expect(throws: MediaPreparationFailure.tooLarge(limit: limit)) { try result.get() }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false))) ?? [] == [])
        #expect((try? FileManager.default.contentsOfDirectory(atPath: area.directory.path(percentEncoded: false))) ?? [] == [])
    }

    /// A preparation for an account whose directory is gone (the logout journal's wipe retired it while the user chose
    /// the file) fails as a storage failure and creates neither the account directory nor `staging/` (EI 1.11).
    @Test func preparationForARetiredAccountDirectoryFailsAndCreatesNothing() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "notes.txt")
        try Data(String(repeating: "notes\n", count: 50).utf8).write(to: source)
        let accounts = scratch.appending(path: "accounts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: false)
        let directory = accounts.appending(path: "k", directoryHint: .isDirectory)
        let preparer = MediaPreparer(
            staging: AccountFolder(["staging"], in: directory), temporary: TemporaryPlaintextArea(root: scratch.appending(path: "tmp"), processID: 3),
            mediaConfig: .unknown(.notYetLoaded))

        // Act
        let result = await Result { () async throws(MediaPreparationFailure) in try await preparer.prepare(source, name: "notes.txt") }

        // Assert
        #expect(throws: MediaPreparationFailure.storage(.io)) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// A duration AVFoundation could not load is no duration, never a measured zero declared as
    /// `info.duration: 0`.
    @Test func durationThatCannotBeLoadedIsNone() {
        // Arrange
        let loaded = Double?.none

        // Act
        let duration = AttachmentDuration(loadedSeconds: loaded)

        // Assert
        #expect(duration == .none)
    }

    /// A loaded duration is measured in whole milliseconds; an indefinite (NaN), infinite or negative one is
    /// no duration.
    @Test(arguments: [
        LoadedDurationCase(seconds: 2.5, expected: 2_500),
        LoadedDurationCase(seconds: 0, expected: 0),
        LoadedDurationCase(seconds: .nan, expected: nil),
        LoadedDurationCase(seconds: .infinity, expected: nil),
        LoadedDurationCase(seconds: -1, expected: nil),
    ])
    func loadedDurationIsMeasuredInWholeMilliseconds(_ sample: LoadedDurationCase) throws {
        // Arrange
        let expected =
            try sample.expected.map { try AttachmentDuration.measured(MediaDuration(milliseconds: $0)) } ?? AttachmentDuration.none

        // Act
        let duration = AttachmentDuration(loadedSeconds: sample.seconds)

        // Assert
        #expect(duration == expected)
    }

    /// The plaintext of staged ciphertext.
    private func decrypt(_ staged: StagedCiphertext) throws -> Data {
        let verdict = try AttachmentCipher.decrypt(
            source: FixtureBytes(data: try Data(contentsOf: staged.file.url)), encryption: staged.encryption, into: MemoryAttachmentSink())
        guard case .hashMatches(let sink) = verdict else {
            throw StagedDecryptionFailure.hashMismatch
        }
        return Data(sink.bytes)
    }
}

/// A duration as AVFoundation reported it and the milliseconds it should be measured as (`nil`: none).
struct LoadedDurationCase: Sendable, CustomTestStringConvertible {
    /// The reported seconds.
    let seconds: Double
    /// The expected milliseconds.
    let expected: Int64?

    /// The seconds, as the test's name.
    var testDescription: String { "\(seconds) s" }
}

/// Why staged ciphertext did not open.
enum StagedDecryptionFailure: Error {
    /// The hash did not match.
    case hashMismatch
}
