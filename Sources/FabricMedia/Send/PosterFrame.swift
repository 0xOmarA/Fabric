internal import AVFoundation
internal import CoreGraphics
internal import FabricProtocol
internal import Foundation
internal import ImageIO

/// A video's poster frame for a send (ES 1.5.7): its first frame, with the track's transform applied, within 800 × 600
/// as a JPEG at quality 0.8, left out when it would not be smaller than the video. Still images are thumbnailed by
/// FabricSync's `AttachmentPreparer` under the same rule (CR-W12-60); this is the AVFoundation half.
enum PosterFrame {
    /// The poster's bounding box.
    static let box = CGSize(width: 800, height: 600)
    /// The poster's JPEG quality.
    static let quality = 0.8

    /// A JPEG poster of the video at `url` within 800 × 600, from its first frame.
    static func render(ofVideo url: URL, originalBytes: Int64) async -> RenderedThumbnail {
        guard let image = await image(ofVideo: url, fitting: box) else {
            return .unavailable(.renderingFailed)
        }
        return encoded(image, originalBytes: originalBytes)
    }

    /// The first display frame, fitted after applying the video's rotation.
    @concurrent
    static func image(ofVideo url: URL, fitting size: CGSize) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = size
        return try? await generator.image(at: .zero).image
    }

    /// `image` as JPEG at quality 0.8, unless that is not smaller than the original file.
    private static func encoded(_ image: CGImage, originalBytes: Int64) -> RenderedThumbnail {
        let data = NSMutableData()
        guard let size = try? PixelSize(width: image.width, height: image.height),
            let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil)
        else {
            return .unavailable(.renderingFailed)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return .unavailable(.renderingFailed)
        }
        guard Int64(data.length) < originalBytes else {
            return .unavailable(.notSmaller)
        }
        return .rendered(data as Data, size)
    }
}

/// A poster rendered in memory.
enum RenderedThumbnail {
    /// JPEG bytes and their pixel size.
    case rendered(Data, PixelSize)
    /// None.
    case unavailable(ThumbnailUnavailable)
}
