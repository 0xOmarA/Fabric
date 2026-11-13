import FabricAPI
import FabricCore
import FabricCrypto
import FabricProtocol
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import ImageIO
import Testing

/// A picture is sent without its location, whatever its format (ES 1.5.7): each fixture carries a planted GPS position
/// and place name where its container keeps them, goes through the preparer the composer and the agent use, and what
/// was staged is decrypted and read by the tests' own `LocationReader`, not by ImageIO or the app's checker.
@Suite(.scratchDirectory) struct PictureLocationTests {
    /// Every format ImageIO reads that a test can write, still and multi-frame, sent from the user's file (the composer)
    /// and from staged ciphertext under the agent's budget, arrives with no trace of the planted location, still a
    /// picture of the same size, and with a thumbnail that carries none either.
    @Test(arguments: LocationCase.all)
    func sentPictureCarriesNoLocation(_ sample: LocationCase) async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "location")
        let fixture = sample.make()
        let original = scratch.appending(path: "original.\(sample.pathExtension)")
        try fixture.write(to: original)
        let staging = AccountFolder(["staging"], in: scratch)
        let staged = try StagingWriter.stage(MemoryByteSource(data: fixture), in: staging, census: .standalone())
        let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))
        let planted = LocationReader.traces(in: fixture)
        let size = PhotoFixtures.pixelSize(of: fixture)

        // Act
        let fromFile = await Self.prepared(preparer, .file(original), budget: .interface)
        let fromAgent = await Self.prepared(preparer, .staged(staged), budget: .agent)

        // Assert
        #expect(!planted.isEmpty, "the fixture must carry the planted location")
        #expect(size != nil, "ImageIO must read the fixture as a picture")
        for (source, outcome) in [("composer", fromFile), ("agent", fromAgent)] {
            switch outcome {
            case .failure(let failure):
                Issue.record("\(sample.name) from the \(source) was not prepared: \(failure)")
            case .success(let prepared):
                let sent = try AttachmentPreparerTests.decrypt(prepared.content, in: staging)
                #expect(LocationReader.traces(in: sent) == [], "\(sample.name) from the \(source) kept its location")
                #expect(PhotoFixtures.pixelSize(of: sent) == size, "\(sample.name) from the \(source) is not the same picture")
                #expect(prepared.kind == .image)
                if case .staged(let thumbnail, _) = prepared.thumbnail {
                    #expect(LocationReader.traces(in: try AttachmentPreparerTests.decrypt(thumbnail, in: staging)) == [])
                }
            }
        }
    }

    /// The preparation of `source`, or why it failed.
    static func prepared(
        _ preparer: AttachmentPreparer, _ source: PreparationSource, budget: PreparationBudget
    ) async -> Result<PreparedAttachment, PreparationOutcomeFailure> {
        do {
            switch try await preparer.prepare(source, name: "picture", budget: budget) {
            case .prepared(let prepared): return .success(prepared)
            case .notAnImage: return .failure(.notAnImage)
            }
        } catch {
            return .failure(.failed(error))
        }
    }
}

/// Why a preparation produced no picture.
enum PreparationOutcomeFailure: Error, CustomStringConvertible {
    /// The preparer read no image.
    case notAnImage
    /// The preparer refused.
    case failed(AttachmentPreparationFailure)

    var description: String {
        switch self {
        case .notAnImage: "not an image"
        case .failed(let failure): "\(failure)"
        }
    }
}

/// One picture format with a planted location.
struct LocationCase: Sendable, CustomTestStringConvertible {
    /// What it is.
    let name: String
    /// Its file extension.
    let pathExtension: String
    /// Builds it.
    let make: @Sendable () -> Data

    var testDescription: String { name }

    /// Every case.
    static let all: [LocationCase] = [
        LocationCase(name: "PNG, EXIF in eXIf (the C3 evidence)", pathExtension: "png") {
            LocationFixtures.png(chunks: [.exif(LocationFixtures.exif())])
        },
        LocationCase(name: "PNG, XMP in iTXt", pathExtension: "png") {
            LocationFixtures.png(chunks: [LocationFixtures.xmpChunk(LocationFixtures.xmp, compressed: false)])
        },
        LocationCase(name: "PNG, compressed XMP and a raw EXIF profile", pathExtension: "png") {
            LocationFixtures.png(chunks: [
                LocationFixtures.xmpChunk(LocationFixtures.xmp, compressed: true), LocationFixtures.rawProfileChunk(LocationFixtures.exif()),
            ])
        },
        LocationCase(name: "JPEG, EXIF, XMP and IPTC", pathExtension: "jpg") {
            LocationFixtures.jpeg(exif: LocationFixtures.exif(), xmp: LocationFixtures.xmp, resources: LocationFixtures.photoshopResources)
        },
        LocationCase(name: "JPEG, a maker note naming a place", pathExtension: "jpg") {
            LocationFixtures.jpeg(exif: LocationFixtures.exif(location: false, makerNote: LocationFixtures.placeMakerNote))
        },
        LocationCase(name: "HEIC", pathExtension: "heic") { LocationFixtures.imageIO(type: "public.heic") },
        LocationCase(name: "AVIF", pathExtension: "avif") { LocationFixtures.imageIO(type: "public.avif") },
        LocationCase(name: "TIFF, EXIF, IPTC and XMP", pathExtension: "tiff") { LocationFixtures.tiff(pages: 1, xmp: LocationFixtures.xmp) },
        LocationCase(name: "GIF, XMP", pathExtension: "gif") { LocationFixtures.gif(frames: 1, xmp: LocationFixtures.xmp) },
        LocationCase(name: "WebP, EXIF and XMP", pathExtension: "webp") {
            LocationFixtures.webp(frames: 1, exif: LocationFixtures.exif(), xmp: LocationFixtures.xmp)
        },
        LocationCase(name: "animated GIF, XMP", pathExtension: "gif") { LocationFixtures.gif(frames: 2, xmp: LocationFixtures.xmp) },
        LocationCase(name: "animated PNG, EXIF in eXIf", pathExtension: "png") {
            LocationFixtures.apng(chunks: [.exif(LocationFixtures.exif())])
        },
        LocationCase(name: "animated WebP, EXIF and XMP", pathExtension: "webp") {
            LocationFixtures.webp(frames: 2, exif: LocationFixtures.exif(), xmp: LocationFixtures.xmp)
        },
        LocationCase(name: "TIFF of two pages", pathExtension: "tiff") { LocationFixtures.tiff(pages: 2, xmp: LocationFixtures.xmp) },
    ]
}
