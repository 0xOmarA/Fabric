internal import CoreGraphics
internal import FabricAPI
internal import FabricCore
internal import FabricProtocol
package import Foundation
internal import ImageIO
internal import UniformTypeIdentifiers
internal import os

/// The ImageIO steps of preparing a picture (ES 1.5.7, AA 7.7): the copies without location written straight into
/// staged ciphertext, and the JPEG thumbnail, which `LocationCheck` reads before it is kept. They moved below G3 from FabricMedia (CR-W12-60), so the interface and the agent
/// remove a location the same way.
package enum ImageRewriter {
    /// The thumbnail's bounding box.
    static let thumbnailBox = CGSize(width: 800, height: 600)
    /// The thumbnail's JPEG quality.
    static let thumbnailQuality = 0.8

    /// The JPEG or HEIC quality of a re-encode, high because it replaces the picture a person chose.
    static let reencodeQuality = 0.9

    /// Writes the picture of `source` as `way` says into `sink` as a file of `type`, every property `LocationNames`
    /// calls a location removed from its metadata; false when ImageIO refuses that way for this picture (a lossless copy
    /// of a format it cannot copy, a type it cannot write). What it writes is not trusted: the preparer checks the staged
    /// bytes with `LocationCheck` after every way.
    static func write(
        _ way: PictureWrite, of source: CGImageSource, type: String, into sink: EncryptingSink
    ) throws(AttachmentPreparationFailure) -> Bool {
        guard let consumer = CipherDataIsland.consumer(sink),
            let destination = CGImageDestinationCreateWithDataConsumer(consumer, type as CFString, 1, nil)
        else {
            return false
        }
        let written: Bool
        switch way {
        case .original, .strippedContainer:
            written = false
        case .lossless:
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: withoutLocation(CGImageSourceCopyMetadataAtIndex(source, 0, nil)),
                kCGImageMetadataShouldExcludeGPS: true,
            ]
            written = CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil)
        case .reencodedKeepingMetadata:
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return false
            }
            CGImageDestinationAddImageAndMetadata(
                destination, image, withoutLocation(CGImageSourceCopyMetadataAtIndex(source, 0, nil)),
                [kCGImageDestinationLossyCompressionQuality: reencodeQuality] as CFDictionary)
            written = CGImageDestinationFinalize(destination)
        case .reencoded:
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return false
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let options: [CFString: Any] = [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: reencodeQuality]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            written = CGImageDestinationFinalize(destination)
        }
        try finished(sink)
        return written
    }

    /// A copy of `metadata` without any property `LocationNames` calls a location, at any depth (a structure such as
    /// IPTC's `LocationShown` goes whole); empty metadata when there is none.
    static func withoutLocation(_ metadata: CGImageMetadata?) -> CGImageMetadata {
        guard let metadata, let mutable = CGImageMetadataCreateMutableCopy(metadata) else {
            return CGImageMetadataCreateMutable()
        }
        var located: Set<String> = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, _ in
            if let prefix = LocationNames.locationPrefix(of: path as String) {
                located.insert(prefix)
            }
            return true
        }
        for path in located {
            CGImageMetadataRemoveTagWithPath(mutable, nil, path as CFString)
        }
        return mutable
    }

    /// Throws the first failure the encrypting sink met while ImageIO wrote into it.
    private static func finished(_ sink: EncryptingSink) throws(AttachmentPreparationFailure) {
        if let failure = sink.failure {
            throw AttachmentPreparationFailure(failure)
        }
    }

    /// A JPEG thumbnail of the image of `source` within 800 × 600 with orientation applied, decoded as `budget` allows
    /// and reported to `decodes` before ImageIO runs, or why there is none.
    static func thumbnail(
        of source: CGImageSource, image: SniffedImage, budget: PreparationBudget, decodes: any ThumbnailDecodeObserver, originalBytes: Int64
    ) -> RenderedThumbnail {
        guard case .pixels(let shown) = image.geometry else {
            return .unavailable(.renderingFailed)
        }
        let scale = min(thumbnailBox.width / Double(shown.width), thumbnailBox.height / Double(shown.height), 1)
        guard let longest = Int(exactly: (Double(max(shown.width, shown.height)) * scale).rounded()).map({ max($0, 1) }) else {
            return .unavailable(.renderingFailed)
        }
        let subsampling: SubsampleFactor
        switch budget.thumbnailDecode(of: image.facts, longest: longest) {
        case .full:
            subsampling = .one
        case .subsampled(let factor):
            subsampling = factor
        case .skipped:
            return .unavailable(.overBudget)
        }
        let request = ThumbnailRequest(of: image.facts, longest: longest, subsampling: subsampling)
        decodes.decoding(request)
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, request.options) else {
            return .unavailable(.renderingFailed)
        }
        return encoded(thumbnail, originalBytes: originalBytes)
    }

    /// The image of `data` re-encoded as a JPEG at full size and `quality`: how the benchmark of ES-B9 makes a camera-like
    /// photo without linking ImageIO itself.
    package static func jpeg(_ data: Data, quality: Double) throws(AttachmentPreparationFailure) -> Data {
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            throw .unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw .unreadable
        }
        return output as Data
    }

    /// `image` as JPEG at quality 0.8, unless that is not smaller than the original file.
    private static func encoded(_ image: CGImage, originalBytes: Int64) -> RenderedThumbnail {
        let data = NSMutableData()
        guard let size = try? PixelSize(width: image.width, height: image.height),
            let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            return .unavailable(.renderingFailed)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: thumbnailQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return .unavailable(.renderingFailed)
        }
        guard Int64(data.length) < originalBytes else {
            return .unavailable(.notSmaller)
        }
        let traces = LocationCheck.traces(in: data as Data)
        guard traces.isEmpty else {
            Log.media.error("a thumbnail was left out: it carried \(traces.map(\.description).sorted(), privacy: .public)")
            return .unavailable(.renderingFailed)
        }
        return .rendered(data as Data, size)
    }
}

/// A thumbnail rendered in memory.
enum RenderedThumbnail {
    /// JPEG bytes and their pixel size.
    case rendered(Data, PixelSize)
    /// None.
    case unavailable(ThumbnailUnavailable)
}

/// One way of writing a picture for sending, in the order the preparer tries them (`PictureWrites`): each result is
/// checked by `LocationCheck` before it is kept, and the next way is tried when it still carries a location.
package enum PictureWrite: Sendable, Equatable, CustomStringConvertible {
    /// The source's own bytes, unchanged.
    case original
    /// ImageIO's lossless copy, the metadata without its location properties (pixels untouched).
    case lossless
    /// The container rewritten by hand with no metadata but the orientation, the image data copied byte for byte
    /// (`ContainerStrip`; PNG).
    case strippedContainer
    /// The pixels re-encoded with the metadata without its location properties.
    case reencodedKeepingMetadata
    /// The pixels re-encoded with no metadata but the orientation: the way known to drop every location.
    case reencoded

    /// Whether this way decodes and encodes the pixels, which the preparation budget must allow.
    var reencodes: Bool {
        switch self {
        case .original, .lossless, .strippedContainer: false
        case .reencodedKeepingMetadata, .reencoded: true
        }
    }

    /// The way for a log line.
    package var description: String {
        switch self {
        case .original: "original"
        case .lossless: "lossless"
        case .strippedContainer: "container stripped"
        case .reencodedKeepingMetadata: "re-encoded with metadata"
        case .reencoded: "re-encoded"
        }
    }
}

/// The ways a picture is written, in order, for a still picture and for one of several frames.
package struct PictureWrites: Sendable, Equatable {
    /// A still picture's ways.
    package let still: [PictureWrite]
    /// The ways of a picture of several frames.
    package let frames: [PictureWrite]

    /// Ways of the caller's choice (a test makes a way that leaves the location in, to prove the check after it).
    package init(still: [PictureWrite], frames: [PictureWrite]) {
        self.still = still
        self.frames = frames
    }

    /// The app's ways: a still picture is copied losslessly by ImageIO, then by hand without its metadata, then
    /// re-encoded keeping its other metadata, then re-encoded with none; a picture of several frames is sent as it is
    /// only when it carries no location.
    package static let standard = PictureWrites(
        still: [.lossless, .strippedContainer, .reencodedKeepingMetadata, .reencoded], frames: [.original])
}
