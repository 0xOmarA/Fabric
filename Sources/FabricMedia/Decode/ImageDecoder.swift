package import CoreGraphics
internal import FabricCore
package import Foundation
internal import ImageIO

/// ImageIO decoding at display size (ES 1.5.4), off every actor.
///
/// The type comes from the bytes (`CGImageSourceGetType`); the event's mimetype is never consulted. The
/// pixel count is read from the properties before any pixel is decoded, so a 200-megapixel bomb is refused
/// as `.tooManyPixels` without allocating it, and a picture whose properties state no size (a PDF page) is not
/// decoded at all: its size cannot be checked (hostile-input audit C11). An animation of more frames than
/// `ReceivedMediaBounds.animationFrames` is decoded as its first frame, so its other frames are never read. The decode is a thumbnail at the target's longer side with the
/// EXIF orientation applied and the pixels decoded here rather than on first draw. Files above 4 MiB are read
/// by ImageIO from disk instead of being loaded into memory first. Callers hold a `DecodeGate` slot, so at
/// most four decodes run at once.
///
/// ```swift
/// let decoding = try await ImageDecoder.decode(.file(cached.url), target: try TargetPixels(640))
/// ```
package enum ImageDecoder {
    /// The largest pixel count decoded (200 MP).
    package static let pixelCap = 200_000_000
    /// Inputs above this size are decoded from their file.
    static let fileThreshold = 4 << 20

    /// Decodes `input` at `target`: a still image, or the first frame and frame count of an animation.
    @concurrent
    package static func decode(_ input: ImageInput, target: TargetPixels) async throws(MediaFailure) -> ImageDecoding {
        let interval = Signposts.begin(.mediaDecode)
        defer { interval.end() }
        let source = try makeSource(input)
        guard let type = CGImageSourceGetType(source).map({ $0 as String }) else {
            throw .unsupportedFormat(.unrecognized)
        }
        _ = try checkedSize(of: source, type: type)
        guard let image = frame(of: source, at: 0, target: target), let first = DecodedImage(image: image) else {
            throw .unsupportedFormat(.uniformType(type))
        }
        let frames = CGImageSourceGetCount(source)
        guard frames > 1, frames <= ReceivedMediaBounds.animationFrames else {
            return .still(first)
        }
        return .animated(AnimatedFrames(input: input, first: first, frameCount: frames, target: target))
    }

    /// The original picture of `input` for Copy Image and the media viewer (hostile-input audit B5): whole when it has at most `pixelLimit` pixels,
    /// scaled down to that many otherwise (`ReceivedMediaBounds.originalPixels`), orientation applied. The size is read from
    /// the properties first, as `decode` reads it, so a picture past the decode cap or one stating no size is refused
    /// before any pixel is allocated.
    @concurrent
    package static func decodeOriginal(_ input: ImageInput, pixelLimit: Int = ReceivedMediaBounds.originalPixels) async throws(MediaFailure)
        -> CGImage
    {
        let source = try makeSource(input)
        guard let type = CGImageSourceGetType(source).map({ $0 as String }) else {
            throw .unsupportedFormat(.unrecognized)
        }
        let size = try checkedSize(of: source, type: type)
        guard let target = try? TargetPixels(min(longerSide(of: size, fitting: pixelLimit), TargetPixels.range.upperBound)),
            let image = frame(of: source, at: 0, target: target)
        else {
            throw .unsupportedFormat(.uniformType(type))
        }
        return image
    }

    /// The longer side of a picture of `size` scaled down so it has at most `pixels` pixels; its own when it has no more.
    static func longerSide(of size: StatedSize, fitting pixels: Int) -> Int {
        let longer = max(size.width, size.height)
        guard size.pixels > pixels, size.pixels > 0 else {
            return max(longer, 1)
        }
        let scale = (Double(max(pixels, 1)) / Double(size.pixels)).squareRoot()
        return max(Int((Double(longer) * scale).rounded(.down)), 1)
    }

    /// The first frame's size from `source`'s properties, refused when they state none (`unsupportedFormat` of `type`)
    /// or when it has more than `pixelCap` pixels.
    private static func checkedSize(of source: CGImageSource, type: String) throws(MediaFailure) -> StatedSize {
        guard let size = statedSize(of: source) else {
            throw .unsupportedFormat(.uniformType(type))
        }
        guard size.pixels <= pixelCap else {
            throw .tooManyPixels
        }
        return size
    }

    /// The image source over `input`. A file at most `fileThreshold` bytes long is read into memory first;
    /// a larger one, or one whose size cannot be read, is read by ImageIO from disk, so an unknown size never
    /// loads an arbitrarily large file whole. A file ImageIO cannot open is a storage failure, not a format.
    static func makeSource(_ input: ImageInput, cache: Bool? = nil) throws(MediaFailure) -> CGImageSource {
        let options = cache.map { [kCGImageSourceShouldCache: $0] as CFDictionary }
        switch input {
        case .data(let data):
            return try source(over: data, options: options)
        case .file(let url):
            switch (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            case .some(let size) where size <= fileThreshold:
                guard let data = try? Data(contentsOf: url) else {
                    throw .storage(.io)
                }
                return try source(over: data, options: options)
            case .some, .none:
                guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
                    throw .storage(.io)
                }
                return source
            }
        }
    }

    /// The image source over bytes in memory.
    private static func source(over data: Data, options: CFDictionary?) throws(MediaFailure) -> CGImageSource {
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            throw .unsupportedFormat(.unrecognized)
        }
        return source
    }

    /// Frame `index` of `source` decoded at `target`, orientation applied, decoded now.
    static func frame(of source: CGImageSource, at index: Int, target: TargetPixels) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: target.value,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }

    /// The first frame's size from its properties, when they state both sides.
    private static func statedSize(of source: CGImageSource) -> StatedSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
        return StatedSize(width: max(width, 0), height: max(height, 0))
    }
}

/// The size a picture's properties state, in pixels.
struct StatedSize: Equatable {
    /// Columns.
    let width: Int
    /// Rows.
    let height: Int

    /// The pixel count; `Int.max` when it overflows.
    var pixels: Int {
        let product = width.multipliedReportingOverflow(by: height)
        return product.overflow ? Int.max : product.partialValue
    }
}

/// Bytes to decode.
package enum ImageInput: Sendable, Hashable {
    /// In memory (decrypted images up to 16 MiB).
    case data(Data)
    /// On disk (plain cached files, larger decrypted images).
    case file(URL)
}

/// What a decode found.
package enum ImageDecoding: Sendable {
    /// One frame.
    case still(DecodedImage)
    /// Several frames; animation is decided after decoding (MEDIA-11).
    case animated(AnimatedFrames)
}

/// The first frame of an animation and what `AnimatedImage` needs to decode the rest.
package struct AnimatedFrames: Sendable {
    /// The bytes.
    package let input: ImageInput
    /// The first frame at display size.
    package let first: DecodedImage
    /// The number of frames.
    package let frameCount: Int
    /// The display size.
    package let target: TargetPixels
}
