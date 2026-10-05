internal import CoreGraphics
internal import FabricCore
package import Foundation
internal import ImageIO

/// ImageIO decoding at display size (ES 1.5.4), off every actor.
///
/// The type comes from the bytes (`CGImageSourceGetType`); the event's mimetype is never consulted. The
/// pixel count is read from the properties before any pixel is decoded, so a 200-megapixel bomb is refused
/// as `.tooManyPixels` without allocating it. The decode is a thumbnail at the target's longer side with the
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
        guard pixelCount(of: source).map({ $0 <= pixelCap }) ?? true else {
            throw .tooManyPixels
        }
        guard let image = frame(of: source, at: 0, target: target), let first = DecodedImage(image: image) else {
            throw .unsupportedFormat(.uniformType(type))
        }
        let frames = CGImageSourceGetCount(source)
        guard frames > 1 else {
            return .still(first)
        }
        return .animated(AnimatedFrames(input: input, first: first, frameCount: frames, target: target))
    }

    /// The image source over `input`. A file at most `fileThreshold` bytes long is read into memory first;
    /// a larger one, or one whose size cannot be read, is read by ImageIO from disk, so an unknown size never
    /// loads an arbitrarily large file whole. A file ImageIO cannot open is a storage failure, not a format.
    static func makeSource(_ input: ImageInput) throws(MediaFailure) -> CGImageSource {
        switch input {
        case .data(let data):
            return try source(over: data)
        case .file(let url):
            switch (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
            case .some(let size) where size <= fileThreshold:
                guard let data = try? Data(contentsOf: url) else {
                    throw .storage(.io)
                }
                return try source(over: data)
            case .some, .none:
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    throw .storage(.io)
                }
                return source
            }
        }
    }

    /// The image source over bytes in memory.
    private static func source(over data: Data) throws(MediaFailure) -> CGImageSource {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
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

    /// The first frame's pixel count from its properties, when they state both sides.
    private static func pixelCount(of source: CGImageSource) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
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
