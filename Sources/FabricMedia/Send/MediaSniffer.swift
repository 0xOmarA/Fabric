internal import AVFoundation
internal import FabricProtocol
import Foundation
internal import UniformTypeIdentifiers

/// Content sniffing of a video or audio file the user chose to send (ES 1.5.7): AVFoundation's tracks decide the kind,
/// the file's content type the MIME type, and the track's natural size through its preferred transform the displayed
/// geometry. Images and other files are sniffed by FabricSync's `AttachmentPreparer` (CR-W12-60).
enum MediaSniffer {
    /// The video or audio file at `url`, or `nil` when AVFoundation reads no audio or video track in it.
    static func sniff(_ url: URL) async -> SniffedAudioVisualMedia? {
        await sniffAudioVisual(url)
    }

    /// Video or audio AVFoundation can read, with its displayed size and duration.
    private static func sniffAudioVisual(_ url: URL) async -> SniffedAudioVisualMedia? {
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
enum SniffedAudioVisualMedia {
    /// A video.
    case video(SniffedAudioVisual)
    /// Audio only.
    case audio(SniffedAudioVisual)

    /// The type.
    var type: SniffedType {
        switch self {
        case .video(let media), .audio(let media): media.type
        }
    }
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

    /// The MIME type of data with no better type.
    static let octetStream = "application/octet-stream"

    /// The facts of `uniformType`, or of generic data when it is `nil`.
    init(uniformType: UTType?) {
        let type = uniformType ?? .data
        mimeText = type.preferredMIMEType ?? Self.octetStream
        pathExtension = type.preferredFilenameExtension.map(SniffedExtension.known) ?? .unknown
    }
}
