internal import AVFoundation
internal import FabricProtocol
import Foundation
internal import ImageIO
internal import UniformTypeIdentifiers

/// Content sniffing of a file the user chose to send (ES 1.5.7): the bytes decide the kind, the MIME type and
/// the post-orientation geometry; the file name's extension is consulted only for files that are neither
/// images nor audio-visual media.
enum MediaSniffer {
    /// What the file is.
    static func sniff(_ url: URL) async -> SniffedMedia {
        if let image = sniffImage(url) {
            return .image(image)
        }
        if let media = await sniffAudioVisual(url) {
            return media
        }
        let type = UTType(filenameExtension: url.pathExtension)
        return .file(SniffedType(uniformType: type))
    }

    /// An image ImageIO recognises: its type, geometry with EXIF orientation applied, and frame count.
    private static func sniffImage(_ url: URL) -> SniffedImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let identifier = CGImageSourceGetType(source).map({ $0 as String }),
            let type = UTType(identifier), type.conforms(to: .image),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else {
            return nil
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        let geometry = (try? PixelSize(width: rotated ? height : width, height: rotated ? width : height))
            .map(AttachmentGeometry.pixels) ?? .none
        let frames: ImageFrames = CGImageSourceGetCount(source) > 1 ? .animated : .still
        return SniffedImage(type: SniffedType(uniformType: type), geometry: geometry, frames: frames)
    }

    /// Video or audio AVFoundation can read, with its displayed size and duration.
    private static func sniffAudioVisual(_ url: URL) async -> SniffedMedia? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.load(.tracks), !tracks.isEmpty else {
            return nil
        }
        let identifier = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
        let duration = AttachmentDuration(loadedSeconds: (try? await asset.load(.duration)).map(\.seconds))
        let video = tracks.first { $0.mediaType == .video }
        guard let video else {
            guard tracks.contains(where: { $0.mediaType == .audio }) else {
                return nil
            }
            return .audio(SniffedAudioVisual(type: SniffedType(uniformType: identifier ?? .audio), geometry: .none, duration: duration))
        }
        let geometry = await Self.displayedGeometry(of: video)
        return .video(SniffedAudioVisual(type: SniffedType(uniformType: identifier ?? .movie), geometry: geometry, duration: duration))
    }

    /// The size `track` is shown at (its natural size through its preferred transform), or `.none` when
    /// either cannot be loaded: a guessed size or rotation would be declared in `info.w` and `info.h`.
    private static func displayedGeometry(of track: AVAssetTrack) async -> AttachmentGeometry {
        guard let natural = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) else {
            return .none
        }
        let shown = natural.applying(transform)
        return geometry(width: abs(shown.width), height: abs(shown.height))
    }
}

extension MediaSniffer {
    /// The integer geometry of a displayed size, or `.none` when a side is not a finite whole number of
    /// pixels within `PixelSize.sideRange` (a track may report anything).
    static func geometry(width: Double, height: Double) -> AttachmentGeometry {
        guard let width = Int(exactly: width.rounded()), let height = Int(exactly: height.rounded()),
            let size = try? PixelSize(width: width, height: height)
        else {
            return .none
        }
        return .pixels(size)
    }
}

/// What sniffing found.
enum SniffedMedia {
    /// An image.
    case image(SniffedImage)
    /// A video.
    case video(SniffedAudioVisual)
    /// Audio only.
    case audio(SniffedAudioVisual)
    /// Anything else.
    case file(SniffedType)

    /// The message kind.
    var kind: AttachmentKind {
        switch self {
        case .image: .image
        case .video: .video
        case .audio: .audio
        case .file: .file
        }
    }

    /// The type.
    var type: SniffedType {
        switch self {
        case .image(let image): image.type
        case .video(let media), .audio(let media): media.type
        case .file(let type): type
        }
    }
}

/// A sniffed image.
struct SniffedImage {
    /// Its type.
    let type: SniffedType
    /// Its displayed size.
    let geometry: AttachmentGeometry
    /// One frame or several.
    let frames: ImageFrames
}

/// Whether an image has one frame or several.
enum ImageFrames {
    /// One frame: metadata is rewritten without GPS.
    case still
    /// Several frames: the original bytes are sent unchanged (MEDIA-11).
    case animated
}

/// A sniffed video or audio file.
struct SniffedAudioVisual {
    /// Its type.
    let type: SniffedType
    /// Its displayed size (video only).
    let geometry: AttachmentGeometry
    /// Its duration.
    let duration: AttachmentDuration
}

/// A sniffed type: the MIME type and file extension it implies.
struct SniffedType {
    /// The MIME type's text (`application/octet-stream` when the type names none).
    let mimeText: String
    /// The preferred extension, for a file name that leaves nothing.
    let pathExtension: SniffedExtension
    /// The type identifier, for ImageIO destinations.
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
}
