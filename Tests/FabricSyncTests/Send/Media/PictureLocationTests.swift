import CoreGraphics
import CryptoKit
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
    /// The guarantee, for every format ImageIO reads that a test can write, still and multi-frame, from the user's file
    /// (the composer) and from staged ciphertext under the agent's budget: what is staged for upload carries no trace of
    /// the planted location and is the same picture, or nothing is staged and the preparation says why. A thumbnail
    /// carries none either.
    @Test(arguments: LocationCase.all)
    func pictureIsNeverStagedWithItsLocation(_ sample: LocationCase) async throws {
        // Arrange
        let run = try LocationRun(sample)

        // Act
        let outcomes = await run.prepareBothWays()

        // Assert
        #expect(!LocationReader.traces(in: run.fixture).isEmpty, "the fixture must carry the planted location")
        #expect(run.size != nil, "ImageIO must read the fixture as a picture")
        for (source, outcome) in outcomes {
            switch outcome {
            case .failure(.failed(.locationNotRemovable)), .failure(.failed(.locationNotCheckable)):
                continue
            case .failure(let failure):
                Issue.record("\(sample.name) from the \(source) failed unexpectedly: \(failure)")
            case .success(let prepared):
                let sent = try AttachmentPreparerTests.decrypt(prepared.content, in: run.staging)
                #expect(LocationReader.traces(in: sent) == [], "\(sample.name) from the \(source) kept its location")
                #expect(PhotoFixtures.pixelSize(of: sent) == run.size, "\(sample.name) from the \(source) is not the same picture")
                if case .staged(let thumbnail, _) = prepared.thumbnail {
                    #expect(LocationReader.traces(in: try AttachmentPreparerTests.decrypt(thumbnail, in: run.staging)) == [])
                }
            }
        }
    }

    /// The still pictures a person sends (HEIC, JPEG, PNG, and AVIF, GIF and TIFF) are sent as pictures, not refused:
    /// their location removed, the same picture.
    @Test(arguments: LocationCase.still)
    func stillPictureIsSentWithoutItsLocation(_ sample: LocationCase) async throws {
        // Arrange
        let run = try LocationRun(sample)

        // Act
        let outcomes = await run.prepareBothWays()

        // Assert
        for (source, outcome) in outcomes {
            guard case .success(let prepared) = outcome else {
                Issue.record("\(sample.name) from the \(source) was not sent: \(outcome)")
                continue
            }
            let sent = try AttachmentPreparerTests.decrypt(prepared.content, in: run.staging)
            #expect(prepared.kind == .image)
            #expect(LocationReader.traces(in: sent) == [], "\(sample.name) from the \(source) kept its location")
            #expect(PhotoFixtures.pixelSize(of: sent) == run.size)
        }
    }

    /// The check after the write, on its own: a first way that leaves the location in on purpose (the picture's own
    /// bytes) is caught by reading the staged file back, deleted, and the next way's clean result is what is staged.
    @Test func checkAfterTheWriteCatchesALocationTheWriteLeftIn() async throws {
        // Arrange
        let run = try LocationRun(LocationCase.evidence, writes: PictureWrites(still: [.original, .reencoded], frames: [.original]))

        // Act
        let outcomes = await run.prepareBothWays()
        let left = try run.stagedNames()

        // Assert
        for (source, outcome) in outcomes {
            guard case .success(let prepared) = outcome else {
                Issue.record("the \(source)'s picture was not sent: \(outcome)")
                continue
            }
            let sent = try AttachmentPreparerTests.decrypt(prepared.content, in: run.staging)
            #expect(sent != run.fixture, "the \(source)'s picture was sent as it was")
            #expect(LocationReader.traces(in: sent) == [])
            #expect(PhotoFixtures.pixelSize(of: sent) == run.size)
        }
        let kept = outcomes.compactMap { try? $0.1.get() }.flatMap { prepared -> [String] in
            guard case .staged(let thumbnail, _) = prepared.thumbnail else {
                return [prepared.content.name]
            }
            return [prepared.content.name, thumbnail.name]
        }
        #expect(left == Set(kept), "a result the check refused was left in staging")
    }

    /// When every way leaves the location in, nothing is sent: the preparation fails with `locationNotRemovable`, the
    /// composer's message says the picture was not sent because its location could not be removed, and staging holds
    /// nothing of it (the agent's staged source stays for its owner).
    @Test func pictureIsRefusedWhenNoWayRemovesItsLocation() async throws {
        // Arrange
        let run = try LocationRun(LocationCase.evidence, writes: PictureWrites(still: [.original], frames: [.original]))

        // Act
        let outcomes = await run.prepareBothWays()
        let left = try run.stagedNames()

        // Assert
        for (source, outcome) in outcomes {
            guard case .failure(.failed(.locationNotRemovable)) = outcome else {
                Issue.record("the \(source)'s picture was not refused: \(outcome)")
                continue
            }
        }
        #expect(left == [run.stagedSource.file.url.lastPathComponent])
    }

    /// A refusal says which it is: a picture whose location was found and not removed (an animated GIF naming a place
    /// in its XMP, offered only its own bytes) is `locationNotRemovable`; one no way could write at all (a still WebP
    /// offered only ImageIO's lossless copy, which cannot write WebP) is `locationNotCheckable`, and claims no location.
    @Test(arguments: [
        PictureRefusalCase(sample: LocationCase.others[1], writes: PictureWrites(still: [.original], frames: [.original]), refusal: .locationNotRemovable),
        PictureRefusalCase(sample: LocationCase.others[0], writes: PictureWrites(still: [.lossless], frames: [.lossless]), refusal: .locationNotCheckable),
    ])
    func refusalSaysWhetherALocationWasFound(_ refusal: PictureRefusalCase) async throws {
        // Arrange
        let run = try LocationRun(refusal.sample, writes: refusal.writes)

        // Act
        let outcomes = await run.prepareBothWays()

        // Assert
        for (source, outcome) in outcomes {
            guard case .failure(.failed(let failure)) = outcome else {
                Issue.record("\(refusal.sample.name) from the \(source) was not refused: \(outcome)")
                continue
            }
            #expect(failure == refusal.refusal, "\(refusal.sample.name) from the \(source)")
        }
    }

    /// A picture of several frames stays one without its location: an animated GIF, PNG and WebP and a two-page TIFF
    /// arrive with as many frames, each frame's pixels and delay and the loop count as they were, and still pictures in
    /// WebP (which ImageIO cannot write) are rewritten by hand the same way.
    @Test(arguments: LocationCase.others)
    func animationStaysAnAnimationWithoutItsLocation(_ sample: LocationCase) async throws {
        // Arrange
        let run = try LocationRun(sample)

        // Act
        let outcomes = await run.prepareBothWays()

        // Assert
        for (source, outcome) in outcomes {
            guard case .success(let prepared) = outcome else {
                Issue.record("\(sample.name) from the \(source) was not sent: \(outcome)")
                continue
            }
            let sent = try AttachmentPreparerTests.decrypt(prepared.content, in: run.staging)
            #expect(prepared.kind == .image)
            #expect(LocationReader.traces(in: sent) == [], "\(sample.name) from the \(source) kept its location")
            #expect(Self.frames(of: sent) == Self.frames(of: run.fixture), "\(sample.name) from the \(source) lost frames or timing")
        }
    }

    /// Each frame's decoded pixels and delay, and the loop count, as ImageIO reads them.
    static func frames(of data: Data) -> [String] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return []
        }
        let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let loops = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary].compactMap {
            ((container?[$0] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] ?? (container?[$0] as? [CFString: Any])?[kCGImagePropertyAPNGLoopCount]
                ?? (container?[$0] as? [CFString: Any])?[kCGImagePropertyWebPLoopCount]) as? NSNumber
        }
        return ["loops \(loops.map(\.intValue))"]
            + (0..<CGImageSourceGetCount(source)).map { index in
                let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let delays = [
                    (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime), (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime),
                    (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPDelayTime),
                ].compactMap { ((properties?[$0.0] as? [CFString: Any])?[$0.1] as? NSNumber)?.doubleValue }
                let image = CGImageSourceCreateImageAtIndex(source, index, nil)
                let pixels = image?.dataProvider?.data.map { SHA256.hash(data: $0 as Data).description } ?? "none"
                return "frame \(index): \(image?.width ?? 0)x\(image?.height ?? 0) delay \(delays) pixels \(pixels)"
            }
    }

    /// What must stay: a JPEG's compressed picture is kept byte for byte with its orientation and camera, a PNG's and a
    /// HEIC's pixels are unchanged and the HEIC keeps its orientation, while the location goes.
    @Test(arguments: [LosslessCase.jpeg, .png, .heic])
    func locationGoesAndThePictureStays(_ sample: LosslessCase) async throws {
        // Arrange
        let run = try LocationRun(sample.location)

        // Act
        let outcomes = await run.prepareBothWays()

        // Assert
        for (source, outcome) in outcomes {
            guard case .success(let prepared) = outcome else {
                Issue.record("\(sample) from the \(source) was not sent: \(outcome)")
                continue
            }
            let sent = try AttachmentPreparerTests.decrypt(prepared.content, in: run.staging)
            #expect(LocationReader.traces(in: sent) == [])
            #expect(Self.orientation(of: sent) == Self.orientation(of: run.fixture), "\(sample) from the \(source) lost its orientation")
            #expect(Self.pixels(of: sent) == Self.pixels(of: run.fixture), "\(sample) from the \(source) changed its pixels")
            if sample == .jpeg {
                #expect(Self.scan(of: sent) == Self.scan(of: run.fixture), "the JPEG from the \(source) was re-encoded")
                #expect(Self.make(of: sent) == Planted.make)
            }
        }
    }

    /// The app's check finds every planted location the tests' reader finds, and none in pictures that carry none.
    @Test(arguments: LocationCase.all)
    func checkFindsThePlantedLocation(_ sample: LocationCase) {
        // Arrange
        let fixture = sample.make()

        // Act
        let traces = LocationCheck.traces(in: fixture)

        // Assert
        #expect(!traces.isEmpty)
    }

    /// No false alarm: a camera-like JPEG, PNG and HEIC without a location, as ImageIO writes them, pass the check.
    @Test func checkPassesPicturesWithoutALocation() {
        // Arrange
        let clean = [
            PhotoFixtures.jpeg(width: 640, height: 480, orientation: 6, comment: "a comment"), PhotoFixtures.png(width: 320, height: 240),
            PhotoFixtures.heic(width: 640, height: 480), LocationFixtures.jpeg(exif: LocationFixtures.exif(location: false)),
            LocationFixtures.png(chunks: [.exif(LocationFixtures.exif(location: false))]),
        ]

        // Act
        let traces = clean.map { LocationCheck.traces(in: $0) }

        // Assert
        #expect(traces == Array(repeating: [], count: clean.count))
    }

    // MARK: Reading what was sent, by ImageIO only where location is not the question

    /// The EXIF orientation ImageIO reads.
    static func orientation(of data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        return (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    }

    /// The camera maker ImageIO reads.
    static func make(of data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        else {
            return nil
        }
        return tiff[kCGImagePropertyTIFFMake] as? String
    }

    /// The decoded pixels of the first image.
    static func pixels(of data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return image.dataProvider?.data as Data?
    }

    /// A JPEG's entropy-coded data, from its start of scan to its end.
    static func scan(of data: Data) -> Data? {
        let bytes = Array(data)
        guard let start = (0..<(bytes.count - 1)).first(where: { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xDA }) else {
            return nil
        }
        return Data(bytes[start...])
    }
}

/// One fixture staged for both preparations.
struct LocationRun {
    /// The fixture's bytes.
    let fixture: Data
    /// Its pixel size as ImageIO reads it.
    let size: FixtureSize?
    /// The staging folder.
    let staging: AccountFolder
    /// The fixture as the user's file.
    let original: URL
    /// The fixture as staged ciphertext (the agent's source).
    let stagedSource: StagedCiphertext
    /// The preparer.
    let preparer: AttachmentPreparer

    /// A run of `sample`, the preparer writing pictures as `writes` says.
    init(_ sample: LocationCase, writes: PictureWrites = .standard) throws {
        let scratch = try TestScratch.newFolder(named: "location")
        fixture = sample.make()
        size = PhotoFixtures.pixelSize(of: fixture)
        original = scratch.appending(path: "original.\(sample.pathExtension)")
        try fixture.write(to: original)
        staging = AccountFolder(["staging"], in: scratch)
        stagedSource = try StagingWriter.stage(MemoryByteSource(data: fixture), in: staging, census: .standalone())
        preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded), writes: writes)
    }

    /// The preparation from the user's file under the interface's budget and from staged ciphertext under the agent's.
    func prepareBothWays() async -> [(String, Result<PreparedAttachment, PreparationOutcomeFailure>)] {
        [
            ("composer", await Self.prepared(preparer, .file(original), budget: .interface)),
            ("agent", await Self.prepared(preparer, .staged(stagedSource), budget: .agent)),
        ]
    }

    /// The names of the files in staging.
    func stagedNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false)))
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

/// A picture and the refusal it must meet.
struct PictureRefusalCase: Sendable, CustomTestStringConvertible {
    /// The picture.
    let sample: LocationCase
    /// The ways the preparer is offered.
    let writes: PictureWrites
    /// The refusal.
    let refusal: AttachmentPreparationFailure

    var testDescription: String { sample.name }
}

/// A picture whose format has a lossless path, with its location and what must stay.
enum LosslessCase: Sendable, CustomTestStringConvertible {
    /// A JPEG turned 90°, with Make, GPS, XMP and IPTC.
    case jpeg
    /// A PNG with GPS in eXIf.
    case png
    /// A HEIC turned 90°, with GPS and IPTC, written by ImageIO.
    case heic

    /// The case to run.
    var location: LocationCase {
        switch self {
        case .jpeg:
            LocationCase(name: "JPEG turned 90°", pathExtension: "jpg") {
                LocationFixtures.jpeg(
                    exif: LocationFixtures.exif(orientation: 6), xmp: LocationFixtures.xmp, resources: LocationFixtures.photoshopResources)
            }
        case .png: LocationCase.evidence
        case .heic: LocationCase(name: "HEIC turned 90°", pathExtension: "heic") { LocationFixtures.imageIO(type: "public.heic", orientation: 6) }
        }
    }

    var testDescription: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC"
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

    /// The C3 evidence's shape: a PNG with the location in its eXIf chunk.
    static let evidence = LocationCase(name: "PNG, EXIF in eXIf (the C3 evidence)", pathExtension: "png") {
        LocationFixtures.png(chunks: [.exif(LocationFixtures.exif())])
    }

    /// The still pictures.
    static let still: [LocationCase] = [
        evidence,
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
    ]

    /// Pictures of several frames, and a still format ImageIO cannot write.
    static let others: [LocationCase] = [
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

    /// Every case.
    static let all = still + others
}
