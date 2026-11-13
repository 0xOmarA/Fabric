package import CoreGraphics
internal import Foundation
internal import ImageIO

/// The picture a user picks for their profile photo, made fit to upload (ES 3.2, `edge.profilePhoto`; R163): the
/// image with its orientation applied, cropped to the square the Photo sheet framed (`ProfilePhotoCrop`; DESIGN 3.24.2)
/// when it gives one, scaled so its longer side is at most `maximumSide` pixels and encoded as JPEG,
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

    /// `input` rendered for upload under `limit` bytes (no limit when `nil`), cropped to `crop` first when it is given.
    package static func render(_ input: ImageInput, crop: ProfilePhotoCrop? = nil, limit: Int64?) throws(ProfilePhotoRenderingFailure)
        -> RenderedProfilePhoto
    {
        let created: CGImageSource? =
            switch input {
            case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        guard let source = created, CGImageSourceGetCount(source) > 0 else {
            throw .unreadable
        }
        let whole: CGSize?
        if crop != nil {
            guard let full = oriented(source) else {
                throw .unreadable
            }
            whole = CGSize(width: full.width, height: full.height)
        } else {
            whole = nil
        }
        var side = maximumSide
        while side >= minimumSide {
            let made: CGImage? =
                if let crop, let whole { cropped(source, crop: crop, whole: whole, side: side) } else { scaled(source, side: side) }
            guard let image = made else {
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

    /// The picture of `input` with its orientation applied and its longer side at most `side` pixels, as the Photo sheet
    /// shows it before anything is uploaded (DESIGN 3.24.2); nil when `input` is not an image ImageIO reads.
    package static func preview(_ input: ImageInput, side: Int) -> CGImage? {
        let created: CGImageSource? =
            switch input {
            case .data(let data): CGImageSourceCreateWithData(data as CFData, nil)
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        guard let source = created, CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        return scaled(source, side: side)
    }

    /// The whole image of `source` with its orientation applied, at its own size.
    static func oriented(_ source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
        return scaled(source, side: max(width, height))
    }

    /// The square `crop` keeps of `source` (whose oriented picture is `whole` pixels), at most `side` pixels on a side:
    /// the oriented picture decoded at the size that makes the square that small, then cropped, so no pixel buffer is
    /// drawn by hand.
    private static func cropped(_ source: CGImageSource, crop: ProfilePhotoCrop, whole: CGSize, side: Int) -> CGImage? {
        let square = max(crop.width * Double(whole.width), 1)
        let factor = min(1, Double(side) / square)
        let longer = Double(max(whole.width, whole.height))
        guard let image = scaled(source, side: max(Int((longer * factor).rounded()), 1)) else {
            return nil
        }
        return crop.applied(to: image)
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

/// The square of a picture a profile photo keeps (DESIGN 3.24.2's Photo sheet: the square behind its circle), as
/// fractions of the picture with its orientation applied, from its top-left corner: `x` and `width` of its width, `y`
/// and `height` of its height.
package struct ProfilePhotoCrop: Sendable, Hashable {
    /// The square's left edge.
    package let x: Double
    /// The square's top edge.
    package let y: Double
    /// The square's width.
    package let width: Double
    /// The square's height.
    package let height: Double

    /// A crop of its parts, each clamped to the picture.
    package init(x: Double, y: Double, width: Double, height: Double) {
        self.width = min(max(width, 0), 1)
        self.height = min(max(height, 0), 1)
        self.x = min(max(x, 0), 1 - self.width)
        self.y = min(max(y, 0), 1 - self.height)
    }

    /// The whole picture.
    package static let whole = ProfilePhotoCrop(x: 0, y: 0, width: 1, height: 1)

    /// The part of `image` this crop keeps, in whole pixels; nil when it keeps none.
    func applied(to image: CGImage) -> CGImage? {
        let rect = CGRect(
            x: (x * Double(image.width)).rounded(), y: (y * Double(image.height)).rounded(), width: (width * Double(image.width)).rounded(),
            height: (height * Double(image.height)).rounded())
        guard rect.width >= 1, rect.height >= 1 else {
            return nil
        }
        return image.cropping(to: rect)
    }
}

/// Why a picked picture cannot become a profile photo.
package enum ProfilePhotoRenderingFailure: Error, Sendable, Equatable {
    /// The file is not an image ImageIO can read.
    case unreadable
    /// Even the smallest rendering is larger than the server's `m.upload.size`.
    case tooLarge
}
