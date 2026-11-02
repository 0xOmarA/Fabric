internal import CoreGraphics
internal import FabricProtocol
package import Foundation
internal import ImageIO
internal import UniformTypeIdentifiers

/// The ImageIO steps of preparing a still image (ES 1.5.7, AA 7.7): the GPS-free copy written straight into staged
/// ciphertext, and the JPEG thumbnail. They moved below G3 from FabricMedia (CR-W12-60), so the interface and the agent
/// remove a location the same way.
package enum ImageRewriter {
    /// The thumbnail's bounding box.
    static let thumbnailBox = CGSize(width: 800, height: 600)
    /// The thumbnail's JPEG quality.
    static let thumbnailQuality = 0.8

    /// Writes the still image of `source` without GPS metadata into `sink`, by a lossless metadata rewrite
    /// (`CGImageDestinationCopyImageSource` with `kCGImageMetadataShouldExcludeGPS`), the source's other metadata merged
    /// in because a bare copy drops all of it, orientation included. A format the rewrite does not support is
    /// re-encoded with the GPS dictionary removed, when `budget` allows a re-encode of `pixels`; otherwise the image is
    /// refused rather than sent with its location.
    static func withoutLocation(
        _ source: CGImageSource, type: String, pixels: Int64, budget: PreparationBudget, into sink: EncryptingSink
    ) throws(AttachmentPreparationFailure) {
        guard let consumer = CipherDataIsland.consumer(sink),
            let destination = CGImageDestinationCreateWithDataConsumer(consumer, type as CFString, 1, nil)
        else {
            throw .unreadable
        }
        let lossless: [CFString: Any] = [
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageDestinationMetadata: CGImageSourceCopyMetadataAtIndex(source, 0, nil) as Any,
            kCGImageDestinationMergeMetadata: true,
        ]
        if CGImageDestinationCopyImageSource(destination, source, lossless as CFDictionary, nil) {
            try finished(sink)
            return
        }
        guard budget.allowsReencoding(pixels: pixels) else {
            throw .locationNotRemovable
        }
        let reencoded: [CFString: Any] = [kCGImagePropertyGPSDictionary: kCFNull as Any]
        CGImageDestinationAddImageFromSource(destination, source, 0, reencoded as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try finished(sink)
            throw .unreadable
        }
        try finished(sink)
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
