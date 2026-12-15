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
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let marker = "FABRIC-PLAINTEXT-MARKER-7f3a"
        let document = scratch.appending(path: "notes.txt")
        try Data(String(repeating: marker + "\n", count: 500).utf8).write(to: document)
        let photo = scratch.appending(path: "photo.jpg")
        try PhotoFixtures.jpeg(width: 1_600, height: 1_200, location: .at(latitude: 51.5, longitude: 0.12), comment: marker).write(to: photo)
        let staging = AccountFolder(["staging"], in: scratch.appending(path: "accounts/k"))
        try FileManager.default.createDirectory(at: staging.accountDirectory, withIntermediateDirectories: true)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let first = try await preparer.prepareFile(.file(document), name: "notes.txt")
        let second = try await preparer.prepareFile(.file(document), name: "notes.txt")
        let image = try await Self.image(preparer.prepare(.file(photo), name: "photo.jpg", budget: .interface))
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false)).sorted()
        let staged = try names.map { try Data(contentsOf: staging.url.appending(path: $0)) }
        let opened = try Self.decrypt(first.content, in: staging)
        let openedImage = try Self.decrypt(image.content, in: staging)
        let everything = Self.files(under: scratch)

        // Assert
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
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "portrait.jpg")
        try PhotoFixtures.jpeg(width: 2_000, height: 1_000, orientation: 6).write(to: photo)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .known(MediaConfig(uploadSize: 50 << 20)))

        let previews = Mutex<[FixtureSize]>([])

        // Act
        let prepared = try await Self.image(preparer.prepare(.file(photo), name: "portrait.jpg", budget: .interface) { image in
            previews.withLock { $0.append(FixtureSize(width: image.width, height: image.height)) }
        })

        // Assert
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
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let gif = PhotoFixtures.gif(frames: 4, width: 50, height: 50)
        let source = scratch.appending(path: "loop.gif")
        try gif.write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let prepared = try await Self.image(preparer.prepare(.file(source), name: "loop.gif", budget: .interface))

        // Assert
        #expect(prepared.kind == .image)
        #expect(prepared.mimeType.essence == "image/gif")
        #expect(try Self.decrypt(prepared.content, in: staging) == gif)
    }

    /// A file above the server's upload limit is refused before anything is staged.
    @Test func fileAboveUploadLimitIsRefusedBeforeStaging() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "big.bin")
        try Data(count: 2_048).write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .known(MediaConfig(uploadSize: 1_024)))

        // Act
        let result = await Result { () async throws(AttachmentPreparationFailure) in
            try await preparer.prepare(.file(source), name: "big.bin", budget: .interface)
        }

        // Assert
        #expect(throws: AttachmentPreparationFailure.tooLarge(limit: 1_024)) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: staging.url.path(percentEncoded: false)))
    }

    /// A photo within the upload limit whose GPS-free rewrite (which adds an XMP packet) exceeds it is refused, and the
    /// failed preparation leaves no ciphertext in `staging/` and no other file behind.
    @Test func failedPreparationLeavesStagingEmpty() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let photo = scratch.appending(path: "photo.jpg")
        try PhotoFixtures.jpeg(width: 1_600, height: 1_200, location: .at(latitude: 51.5, longitude: 0.12)).write(to: photo)
        let limit = Int64(try Data(contentsOf: photo).count)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .known(MediaConfig(uploadSize: limit)))

        // Act
        let result = await Result { () async throws(AttachmentPreparationFailure) in
            try await preparer.prepare(.file(photo), name: "photo.jpg", budget: .interface)
        }

        // Assert
        #expect(throws: AttachmentPreparationFailure.tooLarge(limit: limit)) { try result.get() }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false))) ?? [] == [])
        #expect(Self.files(under: scratch) == ["photo.jpg"])
    }

    /// A preparation for an account whose directory is gone (the logout journal's wipe retired it while the user chose
    /// the file) fails as an I/O failure and creates neither the account directory nor `staging/` (EI 1.11).
    @Test func preparationForARetiredAccountDirectoryFailsAndCreatesNothing() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "notes.txt")
        try Data(String(repeating: "notes\n", count: 50).utf8).write(to: source)
        let accounts = scratch.appending(path: "accounts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: accounts, withIntermediateDirectories: false)
        let directory = accounts.appending(path: "k", directoryHint: .isDirectory)
        let preparer = AttachmentPreparer(staging: AccountFolder(["staging"], in: directory), mediaConfig: .unknown(.notYetLoaded))

        // Act
        let result = await Result { () async throws(AttachmentPreparationFailure) in
            try await preparer.prepareFile(.file(source), name: "notes.txt")
        }

        // Assert
        #expect(throws: AttachmentPreparationFailure.io) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// The agent's source: a photo with GPS metadata staged as ciphertext is rewritten from ciphertext to ciphertext
    /// (AA 7.7). The result opens to a GPS-free image that keeps its comment, the original's staged file is deleted, and
    /// at no point does any file other than staged ciphertext exist.
    @Test func stagedPhotoLosesItsLocationFromCiphertextToCiphertext() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let staging = AccountFolder(["staging"], in: scratch)
        let marker = "FABRIC-COMMENT-1c9e"
        let photo = PhotoFixtures.jpeg(width: 1_600, height: 1_200, location: .at(latitude: 51.5, longitude: 0.12), comment: marker)
        let original = try StagingWriter.stage(MemoryByteSource(data: photo), in: staging, census: .standalone())
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let prepared = try await Self.image(preparer.prepare(.staged(original), name: "IMG_0001.JPG", budget: .agent))
        let opened = try Self.decrypt(prepared.content, in: staging)
        let left = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false)).sorted()

        // Assert
        guard case .staged(let thumbnail, _) = prepared.thumbnail else {
            Issue.record("expected a thumbnail, got \(prepared.thumbnail)")
            return
        }
        #expect(PhotoFixtures.location(in: photo) != .none)
        #expect(PhotoFixtures.location(in: opened) == .none)
        #expect(opened.range(of: Data(marker.utf8)) != nil)
        #expect(left == [prepared.content.name, thumbnail.name].sorted())
        #expect(!left.contains(original.file.url.lastPathComponent))
        #expect(Self.files(under: scratch) == Set(left.map { "staging/\($0)" }))
        #expect(prepared.name.value == "IMG_0001.JPG")
    }

    /// An agent's staged file that is not an image is taken as it is and sent as `m.file` with the MIME type its first
    /// bytes give, a video included (AA 7.7: AVFoundation stays out of the agent); bytes no signature names are
    /// `application/octet-stream`.
    @Test(arguments: [
        SignatureCase(bytes: [0, 0, 0, 0x18] + Array("ftypmp42".utf8) + Array(repeating: 0, count: 64), mimeType: "video/mp4"),
        SignatureCase(bytes: Array("%PDF-1.7\n".utf8) + Array(repeating: 0x20, count: 64), mimeType: "application/pdf"),
        SignatureCase(bytes: [0xFF, 0xFB, 0x90, 0x64] + Array(repeating: 0, count: 64), mimeType: "audio/mpeg"),
        SignatureCase(bytes: Array(repeating: 7, count: 80), mimeType: "application/octet-stream"),
    ])
    func stagedFileIsSentAsAFileTypedByItsSignature(_ sample: SignatureCase) async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let staging = AccountFolder(["staging"], in: scratch)
        let staged = try StagingWriter.stage(MemoryByteSource(data: Data(sample.bytes)), in: staging, census: .standalone())
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let image = try await preparer.prepare(.staged(staged), name: "clip", budget: .agent)
        let prepared = try await preparer.prepareFile(.staged(staged), name: "clip")

        // Assert
        #expect(image == .notAnImage)
        #expect(prepared.kind == .file)
        #expect(prepared.mimeType.essence == sample.mimeType)
        #expect(prepared.content.name == staged.file.url.lastPathComponent)
        #expect(try Self.decrypt(prepared.content, in: staging) == Data(sample.bytes))
        #expect(prepared.thumbnail == .unavailable(.notApplicable))
    }

    /// AA 7.7's footprint bound, by the decode the preparer hands ImageIO rather than a memory reading: under the agent's
    /// budget a 12-megapixel JPEG, HEIC or PNG staged as ciphertext has its thumbnail decoded at every fourth pixel in
    /// each direction (750 000 pixels, within 4 megapixels; ImageIO's options carry subsample factor 4) and still gets
    /// one (staged, or left out only because it is not smaller than a well-compressed original), and no file other than
    /// staged ciphertext ever exists (the source is staged from memory, the rewrite and the thumbnail go straight into
    /// ciphertext). The interface's budget decodes the same staged photo in full (12 000 000 pixels, no subsample
    /// option), as ES 1.5.7 does.
    @Test(arguments: [PhotoFormat.jpeg, .heic, .png])
    func attachmentPreparerDecodesWithinTheAgentsPixelLimit(_ format: PhotoFormat) async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let staging = AccountFolder(["staging"], in: scratch)
        let photo = format.photo(width: 4_000, height: 3_000)
        let agentSource = try StagingWriter.stage(MemoryByteSource(data: photo), in: staging, census: .standalone())
        let interfaceSource = try StagingWriter.stage(MemoryByteSource(data: photo), in: staging, census: .standalone())
        let agentDecodes = RecordedThumbnailDecodes()
        let interfaceDecodes = RecordedThumbnailDecodes()
        let agent = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded), decodes: agentDecodes)
        let interface = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded), decodes: interfaceDecodes)

        // Act
        let prepared = try await Self.image(agent.prepare(.staged(agentSource), name: "photo", budget: .agent))
        let full = try await Self.image(interface.prepare(.staged(interfaceSource), name: "photo", budget: .interface))
        let agentRequests = agentDecodes.requests
        let interfaceRequests = interfaceDecodes.requests
        let staged = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false))
        let heads = try staged.map { try Data(contentsOf: staging.url.appending(path: $0)).prefix(12) }

        // Assert
        #expect(agentRequests.map(\.subsampling) == [.four])
        #expect(agentRequests.map(\.decodedPixels) == [750_000])
        #expect(agentRequests.allSatisfy { $0.decodedPixels <= PreparationBudget.agentPixelLimit })
        #expect(agentRequests.map { Self.subsampleOption(of: $0) } == [4])
        #expect(interfaceRequests.map(\.subsampling) == [.one])
        #expect(interfaceRequests.map(\.decodedPixels) == [12_000_000])
        #expect(interfaceRequests.map { Self.subsampleOption(of: $0) } == [nil])
        #expect((agentRequests + interfaceRequests).map(\.maxPixelSize) == [800, 800])
        switch prepared.thumbnail {
        case .staged(_, let size): #expect(size == (try PixelSize(width: 800, height: 600)))
        case .unavailable(let reason): #expect(reason == .notSmaller)
        }
        #expect(prepared.geometry == .pixels(try PixelSize(width: 4_000, height: 3_000)))
        #expect(full.geometry == prepared.geometry)
        #expect(Self.files(under: scratch) == Set(staged.map { "staging/\($0)" }))
        #expect(heads.allSatisfy { head in !PhotoFormat.allCases.contains { $0.isHeader(of: head) } })
    }

    /// The agent's budget bounds every decode at 4 megapixels (AA 7.7): a format ImageIO cannot subsample gets no
    /// thumbnail above that, one that can is subsampled until it fits and skipped when even an eighth does not, and a
    /// re-encode (the only way to remove some formats' location) is allowed up to 4 megapixels and refused above. The
    /// interface's budget allows everything, as ES 1.5.7 does.
    @Test(arguments: [
        DecodePlanCase(width: 2_000, height: 2_000, decoding: .fullOnly, agent: .full, reencodes: true),
        DecodePlanCase(width: 2_001, height: 2_000, decoding: .fullOnly, agent: .skipped, reencodes: false),
        DecodePlanCase(width: 1_600, height: 1_200, decoding: .subsampling, agent: .subsampled(.two), reencodes: true),
        DecodePlanCase(width: 12_000, height: 9_000, decoding: .subsampling, agent: .subsampled(.eight), reencodes: false),
        DecodePlanCase(width: 20_000, height: 20_000, decoding: .subsampling, agent: .skipped, reencodes: false),
    ])
    func agentPreparationBoundsEveryDecode(_ sample: DecodePlanCase) {
        // Arrange
        let facts = SniffedImageFacts(width: sample.width, height: sample.height, decoding: sample.decoding)

        // Act
        let agent = PreparationBudget.agent.thumbnailDecode(of: facts, longest: 800)
        let interface = PreparationBudget.interface.thumbnailDecode(of: facts, longest: 800)
        let agentReencodes = PreparationBudget.agent.allowsReencoding(pixels: facts.pixels)
        let interfaceReencodes = PreparationBudget.interface.allowsReencoding(pixels: facts.pixels)

        // Assert
        #expect(agent == sample.agent)
        #expect(interface == .full)
        #expect(agentReencodes == sample.reencodes)
        #expect(interfaceReencodes)
    }

    /// The prepared image of `preparation`, failing the test when the core read no image.
    private static func image(_ preparation: ImagePreparation) throws -> PreparedAttachment {
        guard case .prepared(let prepared) = preparation else {
            throw PreparationExpectation.notAnImage
        }
        return prepared
    }

    /// The subsample factor ImageIO's options of `request` carry, or `nil` when they carry none (a full decode).
    static func subsampleOption(of request: ThumbnailRequest) -> Int? {
        (request.options as NSDictionary)[kCGImageSourceSubsampleFactor as String] as? Int
    }

    /// The plaintext of a staged upload under `staging`.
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

/// A staged file's bytes and the MIME type its signature names.
struct SignatureCase: Sendable, CustomTestStringConvertible {
    /// The bytes.
    let bytes: [UInt8]
    /// The expected MIME type.
    let mimeType: String

    /// The type, as the test's name.
    var testDescription: String { mimeType }
}

/// One image's size and format class and what the agent's budget must plan for it.
struct DecodePlanCase: Sendable, CustomTestStringConvertible {
    /// Width.
    let width: Int
    /// Height.
    let height: Int
    /// Whether the format subsamples.
    let decoding: ImageDecodingKind
    /// The agent's thumbnail plan.
    let agent: ThumbnailDecode
    /// Whether the agent may re-encode it.
    let reencodes: Bool

    /// The size and class, as the test's name.
    var testDescription: String { "\(width) × \(height) \(decoding)" }
}

/// The 12-megapixel formats AA-B4 measures.
enum PhotoFormat: Sendable, CaseIterable, CustomTestStringConvertible {
    /// JPEG.
    case jpeg
    /// HEIC.
    case heic
    /// PNG.
    case png

    /// A photo of this format with GPS metadata.
    func photo(width: Int, height: Int) -> Data {
        let location = FixtureLocation.at(latitude: 48.85, longitude: 2.35)
        return switch self {
        case .jpeg: PhotoFixtures.jpeg(width: width, height: height, location: location)
        case .heic: PhotoFixtures.heic(width: width, height: height, location: location)
        case .png: PhotoFixtures.png(width: width, height: height, location: location)
        }
    }

    /// Whether `head` starts a plaintext file of this format.
    func isHeader(of head: Data) -> Bool {
        switch self {
        case .jpeg: head.starts(with: [0xFF, 0xD8, 0xFF])
        case .heic: head.count >= 8 && head.dropFirst(4).starts(with: Array("ftyp".utf8))
        case .png: head.starts(with: [0x89, 0x50, 0x4E, 0x47])
        }
    }

    /// The format, as the test's name.
    var testDescription: String {
        switch self {
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        case .png: "PNG"
        }
    }
}

/// The thumbnail decodes a preparer asked ImageIO for, in order.
final class RecordedThumbnailDecodes: ThumbnailDecodeObserver {
    /// The requests so far.
    private let recorded = Mutex<[ThumbnailRequest]>([])

    /// The requests so far, in order.
    var requests: [ThumbnailRequest] {
        recorded.withLock { $0 }
    }

    /// Records `request`.
    func decoding(_ request: ThumbnailRequest) {
        recorded.withLock { $0.append(request) }
    }
}

/// Why a preparation test could not read its result.
enum PreparationExpectation: Error {
    /// The core read no image.
    case notAnImage
    /// Staged ciphertext did not open.
    case hashMismatch
}
