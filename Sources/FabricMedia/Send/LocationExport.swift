internal import AVFoundation
internal import Foundation
package import UniformTypeIdentifiers

/// One way of exporting a video or recording without where it was made (ES 1.5.7): AVFoundation's export with its
/// sharing filter (`AVMetadataItemFilter.forSharing()`, which removes location and other identifying metadata), into
/// this process's temporary plaintext area. What it writes is not trusted: `MediaPreparer` stages it and checks the
/// staged bytes with `MediaLocationCheck`.
///
/// Measured on macOS 27 (2026-11-13): a passthrough export with the filter removes a QuickTime movie's `©xyz`, its
/// `com.apple.quicktime.location.ISO6709` and `….location.name` items and the 3GPP `loci` of an MPEG-4 video and of an
/// `.m4a`, and copies the media samples unchanged.
package enum LocationExport: Sendable, Equatable {
    /// The samples copied unchanged into a file of this type.
    case passthrough(OutputType)
    /// The sound re-encoded as AAC in an `.m4a` (audio a passthrough cannot put into an MPEG-4 file: PCM, MP3).
    case appleM4A

    /// The file types an export writes.
    package enum OutputType: Sendable, Equatable {
        /// A QuickTime movie.
        case quickTime
        /// An MPEG-4 video.
        case mpeg4
        /// An MPEG-4 audio file.
        case mpeg4Audio
    }

    /// The ways for a video (`video`) or a recording whose file has `type`, in order: the samples unchanged in the
    /// file's own kind of container, then for a video in a QuickTime movie (which takes any codec an MPEG-4 file does
    /// not), and for a recording its sound re-encoded.
    package static func ways(video: Bool, type: UTType?) -> [LocationExport] {
        guard video else {
            return [.passthrough(.mpeg4Audio), .appleM4A]
        }
        return type?.conforms(to: .quickTimeMovie) == true ? [.passthrough(.quickTime)] : [.passthrough(.mpeg4), .passthrough(.quickTime)]
    }

    /// The type of the file written.
    var outputType: OutputType {
        switch self {
        case .passthrough(let type): type
        case .appleM4A: .mpeg4Audio
        }
    }

    /// The uniform type of the file written.
    var uniformType: UTType {
        switch outputType {
        case .quickTime: .quickTimeMovie
        case .mpeg4: .mpeg4Movie
        case .mpeg4Audio: .mpeg4Audio
        }
    }

    /// The file name extension of the file written (`.m4a` for audio, whose uniform type prefers `.mp4`).
    var pathExtension: String {
        switch outputType {
        case .quickTime: "mov"
        case .mpeg4: "mp4"
        case .mpeg4Audio: "m4a"
        }
    }

    /// AVFoundation's file type of the file written.
    private var fileType: AVFileType {
        switch outputType {
        case .quickTime: .mov
        case .mpeg4: .mp4
        case .mpeg4Audio: .m4a
        }
    }

    /// The export's preset.
    private var preset: String {
        switch self {
        case .passthrough: AVAssetExportPresetPassthrough
        case .appleM4A: AVAssetExportPresetAppleM4A
        }
    }

    /// The file at `source` exported this way into a new file of `temporary`, or nil when AVFoundation cannot export it
    /// so (the container or codec does not allow it); the caller closes the file.
    func run(_ source: URL, in temporary: TemporaryPlaintextArea) async throws(MediaPreparationFailure) -> TemporaryPlaintext? {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: preset) else {
            return nil
        }
        session.metadataItemFilter = .forSharing()
        let reserved: TemporaryPlaintext
        do {
            reserved = try temporary.create()
        } catch {
            throw .storage(error)
        }
        reserved.close()
        let output = TemporaryPlaintext(url: reserved.url.appendingPathExtension(pathExtension))
        do {
            try await session.export(to: output.url, as: fileType)
        } catch {
            output.close()
            return nil
        }
        return output
    }
}
