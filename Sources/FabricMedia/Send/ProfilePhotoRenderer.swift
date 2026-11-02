internal import CoreGraphics
internal import Foundation
internal import ImageIO

/// The picture a user picks for their profile photo, made fit to upload (ES 3.2, `edge.profilePhoto`; R163): the
/// image with its orientation applied, scaled so its longer side is at most `maximumSide` pixels and encoded as JPEG,
/// without any of the original's metadata (a profile photo is public, so neither the camera's GPS position nor its
/// other metadata may leave). When the server states `m.upload.size` and the JPEG is larger, the image is encoded again
/// at a lower quality and then at half the size, until it fits or no smaller encoding is left.
///
/// ```swift
/// let photo = try ProfilePhotoRenderer.render(.file(picked), limit: 1_048_576)
/// ```
package enum ProfilePhotoRenderer {
    /// The longest side of a rendered photo, in pixels.
    package static let maximumSide = 512
    /// The smallest side a rendering scales down to before it gives up.
    static let minimumSide = 32
    /// The JPEG qualities tried at each size, best first.
    static let qualities = [0.85, 0.6, 0.4]

    /// `input` rendered for upload under `limit` bytes (no limit when `nil`).
    package static func render(_ input: ImageInput, limit: Int64?) throws(ProfilePhotoRenderingFailure) -> RenderedProfilePhoto {
        let created: CGImageSource? =
            switch input {
            case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        guard let source = created, CGImageSourceGetCount(source) > 0 else {
            throw .unreadable
        }
        var side = maximumSide
        while side >= minimumSide {
            guard let image = scaled(source, side: side) else {
                throw .unreadable
            }
            for quality in qualities {
                guard let bytes = jpeg(image, quality: quality) else {
                    throw .unreadable
                }
                if limit.map({ Int64(bytes.count) <= $0 }) ?? true {
                    return RenderedProfilePhoto(bytes: bytes, width: image.width, height: image.height)
                }
            }
            side /= 2
        }
        throw .tooLarge
    }

    /// The image of `source` with its orientation applied and its longer side at most `side` pixels.
    private static func scaled(_ source: CGImageSource, side: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// `image` as a JPEG of `quality`, carrying no metadata.
    private static func jpeg(_ image: CGImage, quality: Double) -> [UInt8]? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return [UInt8](data as Data)
    }
}

/// A profile photo ready to upload.
package struct RenderedProfilePhoto: Sendable, Equatable {
    /// The JPEG bytes.
    package let bytes: [UInt8]
    /// Its width in pixels.
    package let width: Int
    /// Its height in pixels.
    package let height: Int

    /// The MIME type of `bytes`.
    package var contentType: String {
        "image/jpeg"
    }
}

/// Why a picked picture cannot become a profile photo.
package enum ProfilePhotoRenderingFailure: Error, Sendable, Equatable {
    /// The file is not an image ImageIO can read.
    case unreadable
    /// Even the smallest rendering is larger than the server's `m.upload.size`.
    case tooLarge
}
