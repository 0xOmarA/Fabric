internal import AVFoundation
internal import CoreGraphics
internal import FabricProtocol
package import Foundation
internal import ImageIO

/// The ImageIO and AVFoundation steps of preparing a send (ES 1.5.7): the GPS-free copy of a still image and
/// the JPEG thumbnail.
package enum ImageRewriter {
    /// Stripped images up to this size stay in memory; larger ones go to a `0600` temporary file.
    static let memoryLimit = 64 << 20
    /// The thumbnail's bounding box.
    static let thumbnailBox = CGSize(width: 800, height: 600)
    /// The thumbnail's JPEG quality.
    static let thumbnailQuality = 0.8

    /// A copy of the still image at `url` without GPS metadata, written by a lossless metadata rewrite
    /// (`CGImageDestinationCopyImageSource` with `kCGImageMetadataShouldExcludeGPS`); a format the rewrite
    /// does not support is re-encoded from its source with the GPS dictionary removed.
    static func withoutLocation(_ url: URL, type: SniffedType, size: Int64, area: TemporaryPlaintextArea) throws(MediaPreparationFailure)
        -> RewrittenImage
    {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw .unreadable
        }
        if size <= memoryLimit {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else {
                throw .unreadable
            }
            try rewrite(source, into: destination)
            return .memory(data as Data)
        }
        let file: TemporaryPlaintext
        do {
            file = try area.create()
        } catch {
            throw .storage(error)
        }
        do throws(MediaPreparationFailure) {
            guard let destination = CGImageDestinationCreateWithURL(file.url as CFURL, type.identifier as CFString, 1, nil) else {
                throw .unreadable
            }
            try rewrite(source, into: destination)
        } catch {
            file.close()
            throw error
        }
        return .file(file)
    }

    /// The image of `input` re-encoded as a JPEG at full size and `quality`: how the benchmark of ES-B9 makes a
    /// camera-like photo without linking ImageIO itself.
    package static func jpeg(_ input: ImageInput, quality: Double) throws(MediaPreparationFailure) -> Data {
        let created: CGImageSource? =
            switch input {
            case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        let data = NSMutableData()
        guard let source = created, let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)
        else {
            throw .unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw .unreadable
        }
        return data as Data
    }

    /// A JPEG thumbnail of the image at `input` within 800 × 600 with orientation applied, or why there is none.
    static func thumbnail(ofImage input: ImageInput, originalBytes: Int64) -> RenderedThumbnail {
        let created: CGImageSource? =
            switch input {
            case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        guard let source = created,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue
        else {
            return .unavailable(.renderingFailed)
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let shown = (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let scale = min(thumbnailBox.width / max(shown.width, 1), thumbnailBox.height / max(shown.height, 1), 1)
        guard let longest = Int(exactly: (max(shown.width, shown.height) * scale).rounded()).map({ max($0, 1) }) else {
            return .unavailable(.renderingFailed)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: longest,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .unavailable(.renderingFailed)
        }
        return encoded(image, originalBytes: originalBytes)
    }

    /// A JPEG thumbnail of the video at `url` within 800 × 600, from its first frame.
    static func thumbnail(ofVideo url: URL, originalBytes: Int64) async -> RenderedThumbnail {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = thumbnailBox
        guard let frame = try? await generator.image(at: .zero) else {
            return .unavailable(.renderingFailed)
        }
        return encoded(frame.image, originalBytes: originalBytes)
    }

    /// `image` as JPEG at quality 0.8, unless that is not smaller than the original file.
    private static func encoded(_ image: CGImage, originalBytes: Int64) -> RenderedThumbnail {
        let data = NSMutableData()
        guard let size = try? PixelSize(width: image.width, height: image.height),
            let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)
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

    /// Writes `source` into `destination` without GPS metadata and finalises it. The source's metadata is
    /// passed in and merged, because a bare copy drops all of it, orientation included.
    private static func rewrite(_ source: CGImageSource, into destination: CGImageDestination) throws(MediaPreparationFailure) {
        let lossless: [CFString: Any] = [
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageDestinationMetadata: CGImageSourceCopyMetadataAtIndex(source, 0, nil) as Any,
            kCGImageDestinationMergeMetadata: true,
        ]
        guard !CGImageDestinationCopyImageSource(destination, source, lossless as CFDictionary, nil) else {
            return
        }
        let reencoded: [CFString: Any] = [kCGImagePropertyGPSDictionary: kCFNull as Any]
        CGImageDestinationAddImageFromSource(destination, source, 0, reencoded as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw .unreadable
        }
    }
}

/// A still image rewritten without GPS metadata.
enum RewrittenImage {
    /// In memory.
    case memory(Data)
    /// In a temporary `0600` file, deleted when staging ends.
    case file(TemporaryPlaintext)
}

/// A thumbnail rendered in memory.
enum RenderedThumbnail {
    /// JPEG bytes and their pixel size.
    case rendered(Data, PixelSize)
    /// None.
    case unavailable(ThumbnailUnavailable)
}
