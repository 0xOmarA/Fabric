internal import CoreGraphics
internal import FabricProtocol
internal import Foundation
internal import ImageIO
internal import UniformTypeIdentifiers

/// Content sniffing of a still or animated image (ES 1.5.7, AA 7.7): ImageIO's reading of the bytes decides whether it
/// is an image, its type and MIME type, its post-orientation geometry and its frame count. The file name is never
/// consulted for an image.
enum ImageSniffer {
    /// The image `source` reads, or `nil` when ImageIO reads no image there.
    static func sniff(_ source: CGImageSource) -> SniffedImage? {
        guard let identifier = CGImageSourceGetType(source).map({ $0 as String }),
            let type = UTType(identifier), type.conforms(to: .image),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        let geometry = (try? PixelSize(width: rotated ? height : width, height: rotated ? width : height)).map(AttachmentGeometry.pixels) ?? .none
        let frames: ImageFrames = CGImageSourceGetCount(source) > 1 ? .animated : .still
        let subsampled: [UTType] = [.jpeg, .heif, .heic, .png, .tiff]
        let decoding: ImageDecodingKind = subsampled.contains { type.conforms(to: $0) } ? .subsampling : .fullOnly
        return SniffedImage(
            type: FileType(uniformType: type), geometry: geometry, frames: frames, orientation: orientation,
            facts: SniffedImageFacts(width: width, height: height, decoding: decoding))
    }
}

/// A sniffed image.
struct SniffedImage {
    /// Its type.
    let type: FileType
    /// Its displayed size.
    let geometry: AttachmentGeometry
    /// One frame or several.
    let frames: ImageFrames
    /// The EXIF orientation of its first frame (1 when it has none).
    let orientation: Int
    /// Its stored size and whether its format decodes subsampled, for the preparation budget.
    let facts: SniffedImageFacts
}

/// Whether an image has one frame or several.
enum ImageFrames {
    /// One frame: metadata is rewritten without GPS.
    case still
    /// Several frames: the original bytes are sent unchanged (MEDIA-11).
    case animated
}

/// A sniffed type: the MIME type and file extension it implies, and its identifier for ImageIO destinations.
struct FileType: Equatable {
    /// The MIME type's text (`application/octet-stream` when the type names none).
    let mimeText: String
    /// The preferred extension, for a file name that leaves nothing.
    let pathExtension: SniffedExtension
    /// The type identifier.
    let identifier: String

    /// The MIME type of data with no better type.
    static let octetStream = "application/octet-stream"

    /// The facts of `uniformType`, or of generic data when it is `nil`.
    init(uniformType: UTType?) {
        let type = uniformType ?? .data
        mimeText = type.preferredMIMEType ?? Self.octetStream
        pathExtension = type.preferredFilenameExtension.map(SniffedExtension.known) ?? .unknown
        identifier = type.identifier
    }

    /// The type the byte-signature table of staged files names by its MIME type, which is kept as the table gives it.
    init(signature mimeText: String) {
        let type = UTType(mimeType: mimeText)
        self.mimeText = mimeText
        pathExtension = type?.preferredFilenameExtension.map(SniffedExtension.known) ?? .unknown
        identifier = (type ?? .data).identifier
    }

    /// The MIME type, `application/octet-stream` when the text does not parse.
    var mimeType: MIMEType {
        get throws(AttachmentPreparationFailure) {
            if let parsed = try? MIMEType(mimeText) {
                return parsed
            }
            do {
                return try MIMEType(Self.octetStream)
            } catch {
                throw .unreadable
            }
        }
    }
}
