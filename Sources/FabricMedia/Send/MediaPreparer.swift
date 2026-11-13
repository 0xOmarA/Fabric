package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import Foundation

/// Makes a user-chosen video or audio file ready for a send command, off the main actor, before the command exists
/// (ES 1.5.7, C91): the half of the preparation that needs AVFoundation, which the agent cannot link (G3, CR-W12-60).
/// Images and every other file are prepared by FabricSync's `AttachmentPreparer`, which the interface's `MediaSends`
/// asks first.
///
/// It sniffs the kind, the type, the displayed size and the duration with AVFoundation, checks the size against the
/// server's upload limit (so the composer says "too large" before any command), renders a video's first frame as a
/// JPEG poster of at most 800 × 600 at quality 0.8 unless it would not be smaller, and stages the file and the poster as
/// ciphertext with fresh keys under random names through FabricAPI's `StagingWriter`, the writer the core stages
/// through too. No plaintext copy is written to `staging/` (attack R2-NOTIFICATIONS-17). Whether the upload is an
/// encrypted attachment is DC's decision (C94).
///
/// ```swift
/// let preparer = MediaPreparer(staging: paths.account(key).stagingFolder, mediaConfig: facts.mediaConfig)
/// if case .prepared(let plan) = try await preparer.prepare(chosenFile, name: chosenFile.lastPathComponent) { ... }
/// ```
package struct MediaPreparer: Sendable {
    /// `accounts/<key>/staging/`, created when missing but never with the account directory.
    package let staging: AccountFolder
    /// The server's media configuration (`m.upload.size`).
    package let mediaConfig: Knowledge<MediaConfig>
    /// Where staging counts its cipher chunks and open files (backbone 6.4).
    private let census: ResourceCensus

    /// A preparer staging into `staging`, counting its staging's cipher chunks and open files in `census`.
    package init(staging: AccountFolder, mediaConfig: Knowledge<MediaConfig>, census: ResourceCensus = .standalone()) {
        self.staging = staging
        self.mediaConfig = mediaConfig
        self.census = census
    }

    /// The plan of sending the video or audio file at `source`, named `name` by the user's system (an untrusted leaf
    /// name), or `.notAudioVisual` when AVFoundation reads no audio or video track in it. The upload limit is checked
    /// against the file's size before anything is staged, and a preparation that fails leaves nothing it staged behind
    /// in `staging/`.
    @concurrent
    package func prepare(_ source: URL, name: String) async throws(MediaPreparationFailure) -> AudioVisualPreparation {
        guard let sniffed = await MediaSniffer.sniff(source) else {
            return .notAudioVisual
        }
        let originalSize = try Self.size(of: source)
        try checkLimit(originalSize)
        let mimeType = try Self.mimeType(sniffed.type)
        let fileName = SafeFileName(untrusted: name, sniffedExtension: sniffed.type.pathExtension)
        switch sniffed {
        case .video(let video):
            let rendered = await PosterFrame.render(ofVideo: source, originalBytes: originalSize)
            let content = try stageFile(source)
            return .prepared(
                try Self.completing(content) { () throws(MediaPreparationFailure) in
                    MediaPlan(
                        content: content, kind: .video, mimeType: mimeType, size: try Self.byteCount(content.file.byteCount),
                        geometry: video.geometry, duration: video.duration, thumbnail: try stage(rendered), name: fileName)
                })
        case .audio(let audio):
            let content = try stageFile(source)
            return .prepared(
                try Self.completing(content) { () throws(MediaPreparationFailure) in
                    MediaPlan(
                        content: content, kind: .audio, mimeType: mimeType, size: try Self.byteCount(content.file.byteCount),
                        geometry: .none, duration: audio.duration, thumbnail: .unavailable(.notApplicable), name: fileName)
                })
        }
    }

    /// Finishes a plan around the already staged `content`, deleting `content` when finishing throws (a poster that
    /// cannot be staged on a full disk, for one). No intent references the file yet and DC 22 deletes staged files only
    /// together with their intent, so without this a failed preparation would leave its ciphertext in `staging/` for
    /// good. A poster that fails to stage removes its own partial file, and it is the last step, so `content` is the only
    /// file left to delete.
    private static func completing(
        _ content: StagedCiphertext, plan: () throws(MediaPreparationFailure) -> MediaPlan
    ) throws(MediaPreparationFailure) -> MediaPlan {
        do {
            return try plan()
        } catch {
            content.remove()
            throw error
        }
    }

    /// Fails with `.tooLarge` when `bytes` exceed the server's stated upload limit.
    private func checkLimit(_ bytes: Int64) throws(MediaPreparationFailure) {
        guard case .known(let config) = mediaConfig, let limit = config.uploadSize, bytes > limit else {
            return
        }
        throw .tooLarge(limit: limit)
    }

    /// Stages the file at `source` as it is.
    private func stageFile(_ source: URL) throws(MediaPreparationFailure) -> StagedCiphertext {
        let bytes: FileByteSource
        do {
            bytes = try FileByteSource(url: source)
        } catch {
            throw .unreadable
        }
        do {
            return try StagingWriter.stage(bytes, in: staging, census: census)
        } catch {
            throw MediaPreparationFailure(error)
        }
    }

    /// Stages a rendered poster with its own key and IV.
    private func stage(_ rendered: RenderedThumbnail) throws(MediaPreparationFailure) -> PreparedThumbnail {
        switch rendered {
        case .rendered(let data, let size):
            do {
                return .staged(try StagingWriter.stage(MemoryByteSource(data: data), in: staging, census: census), size)
            } catch {
                throw MediaPreparationFailure(error)
            }
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }

    /// The size of the file at `url`.
    private static func size(of url: URL) throws(MediaPreparationFailure) -> Int64 {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw .unreadable
        }
        return Int64(size)
    }

    /// A staged size as a byte count.
    private static func byteCount(_ bytes: UInt64) throws(MediaPreparationFailure) -> ByteCount {
        do {
            return try ByteCount(Int64(clamping: bytes))
        } catch {
            throw .tooLarge(limit: ByteCount.maximum)
        }
    }

    /// The MIME type of a sniffed type, `application/octet-stream` when its text does not parse.
    private static func mimeType(_ type: SniffedType) throws(MediaPreparationFailure) -> MIMEType {
        do {
            return try MIMEType(type.mimeText)
        } catch {
            do {
                return try MIMEType(SniffedType.octetStream)
            } catch {
                throw .unreadable
            }
        }
    }
}

/// What `MediaPreparer` made of a file.
package enum AudioVisualPreparation: Sendable, Equatable {
    /// A video or audio file, staged.
    case prepared(MediaPlan)
    /// AVFoundation reads no audio or video track; nothing was staged, and the caller sends it as a file.
    case notAudioVisual
}

/// Why a file could not be prepared.
package enum MediaPreparationFailure: Error, Sendable, Equatable {
    /// The file cannot be read.
    case unreadable
    /// The file is larger than the server's upload limit (`m.upload.size`, in bytes).
    case tooLarge(limit: Int64)
    /// Staging failed (disk full, I/O).
    case storage(MediaStorageFailure)
    /// The attachment cipher failed.
    case cipher
    /// Where the picture was taken could not be removed from it, so it is not sent.
    case locationNotRemovable

    /// The preparation failure of a staging failure.
    package init(_ failure: StagingFailure) {
        switch failure {
        case .cipher: self = .cipher
        case .unreadable: self = .unreadable
        case .full: self = .storage(.full)
        case .io: self = .storage(.io)
        }
    }
}
