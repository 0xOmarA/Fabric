package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricProtocol
package import Foundation
package import UniformTypeIdentifiers
internal import os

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
    /// Where an export without location is written before it is staged.
    private let temporary: TemporaryPlaintextArea
    /// The exports tried when a file carries a location, for a video (`true`) or a recording of `type`.
    private let exports: @Sendable (_ video: Bool, _ type: UTType?) -> [LocationExport]

    /// A preparer staging into `staging`, counting its staging's cipher chunks and open files in `census`, writing
    /// exports into `temporary`.
    package init(
        staging: AccountFolder, mediaConfig: Knowledge<MediaConfig>, census: ResourceCensus = .standalone(),
        temporary: TemporaryPlaintextArea = .current
    ) {
        self.init(staging: staging, mediaConfig: mediaConfig, census: census, temporary: temporary, exports: LocationExport.ways)
    }

    /// A preparer whose exports are `exports` (a test leaves them out to reach the refusal).
    package init(
        staging: AccountFolder, mediaConfig: Knowledge<MediaConfig>, census: ResourceCensus, temporary: TemporaryPlaintextArea,
        exports: @escaping @Sendable (_ video: Bool, _ type: UTType?) -> [LocationExport]
    ) {
        self.staging = staging
        self.mediaConfig = mediaConfig
        self.census = census
        self.temporary = temporary
        self.exports = exports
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
        switch sniffed {
        case .video(let video):
            let rendered = await PosterFrame.render(ofVideo: source, originalBytes: originalSize)
            let clean = try await stageWithoutLocation(source, sniffed: video.type, name: name, located: .video)
            let content = clean.content
            return .prepared(
                try Self.completing(content) { () throws(MediaPreparationFailure) in
                    MediaPlan(
                        content: content, kind: .video, mimeType: try Self.mimeType(clean.type), size: try Self.byteCount(content.byteCount),
                        geometry: video.geometry, duration: video.duration, thumbnail: try stage(rendered), name: clean.name)
                })
        case .audio(let audio):
            let clean = try await stageWithoutLocation(source, sniffed: audio.type, name: name, located: .recording)
            let content = clean.content
            return .prepared(
                try Self.completing(content) { () throws(MediaPreparationFailure) in
                    MediaPlan(
                        content: content, kind: .audio, mimeType: try Self.mimeType(clean.type), size: try Self.byteCount(content.byteCount),
                        geometry: .none, duration: audio.duration, thumbnail: .unavailable(.notApplicable), name: clean.name)
                })
        }
    }

    /// Finishes a plan around the already staged `content`, deleting `content` when finishing throws (a poster that
    /// cannot be staged on a full disk, for one). No intent references the file yet and DC 22 deletes staged files only
    /// together with their intent, so without this a failed preparation would leave its ciphertext in `staging/` for
    /// good. A poster that fails to stage removes its own partial file, and it is the last step, so `content` is the only
    /// file left to delete.
    private static func completing(
        _ content: CheckedCiphertext, plan: () throws(MediaPreparationFailure) -> MediaPlan
    ) throws(MediaPreparationFailure) -> MediaPlan {
        do {
            return try plan()
        } catch {
            content.remove()
            throw error
        }
    }

    /// The file at `source` staged without where it was made: as it is when the staged bytes, read back through the
    /// attachment key by `MediaLocationCheck` (not by AVFoundation), carry no location; otherwise each export in turn,
    /// staged and checked the same way, a result that still carries one deleted. When none is clean nothing stays
    /// staged and the preparation fails: `locationNotRemovable` when a location was found, `locationNotCheckable` when
    /// the check could only not read the file. A video holding a track of words (text, chapters, subtitles, captions) is
    /// refused at once with `locationNotCheckable`: the check cannot read the words, and an export would either keep them
    /// or drop them (a passthrough to MPEG-4 drops a chapter track), changing what the person meant to send.
    private func stageWithoutLocation(
        _ source: URL, sniffed: SniffedType, name: String, located: LocatedMedia
    ) async throws(MediaPreparationFailure) -> CleanMedia {
        var found = false
        switch try admit(try stageFile(source)) {
        case .admitted(let original):
            return CleanMedia(content: original, type: sniffed, name: SafeFileName(untrusted: name, sniffedExtension: sniffed.pathExtension))
        case .refused(let refusal):
            found = refusal.found
            if refusal.holdsWords {
                Log.media.error("a video was not sent: it holds a track of words the location check cannot read")
                throw .locationNotCheckable(located)
            }
        }
        let type = try? source.resourceValues(forKeys: [.contentTypeKey]).contentType
        var tried = 0
        for export in exports(located == .video, type) {
            guard let exported = try await export.run(source, in: temporary) else {
                continue
            }
            defer { exported.close() }
            tried += 1
            try checkLimit(try Self.size(of: exported.url))
            switch try admit(try stageFile(exported.url)) {
            case .admitted(let staged):
                Log.media.notice("a file was staged from an export without its location")
                let exportedType = SniffedType(uniformType: export.uniformType)
                return CleanMedia(content: staged, type: exportedType, name: Self.renamed(name, to: export.pathExtension))
            case .refused(let refusal):
                found = found || refusal.found
            }
        }
        Log.media.error("a file was not sent: none of \(tried, privacy: .public) exports removed its location")
        throw found ? .locationNotRemovable(located) : .locationNotCheckable(located)
    }

    /// `staged` admitted by `LocationGate` as media, or why not; a refused file is deleted.
    private func admit(_ staged: StagedCiphertext) throws(MediaPreparationFailure) -> Admission {
        do {
            return .admitted(try LocationGate.admit(staged, as: .media))
        } catch {
            staged.remove()
            switch error {
            case .found(let traces): return .refused(Refusal(found: true, holdsWords: traces.contains(.unreadableMetadata(.textTrack))))
            case .unreadable(let traces): return .refused(Refusal(found: false, holdsWords: traces.contains(.unreadableMetadata(.textTrack))))
            case .file(let failure): throw failure == .hashMismatch ? .cipher : .unreadable
            }
        }
    }

    /// `name` with `pathExtension` in place of its own, for a file whose container an export changed.
    private static func renamed(_ name: String, to pathExtension: String) -> SafeFileName {
        let base = (name as NSString).deletingPathExtension
        return SafeFileName(untrusted: "\(base.isEmpty ? "file" : base).\(pathExtension)", sniffedExtension: .known(pathExtension))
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

    /// Stages a rendered poster with its own key and IV, left out unless `LocationGate` admits it as a picture.
    private func stage(_ rendered: RenderedThumbnail) throws(MediaPreparationFailure) -> PreparedThumbnail {
        switch rendered {
        case .rendered(let data, let size):
            let staged: StagedCiphertext
            do {
                staged = try StagingWriter.stage(MemoryByteSource(data: data), in: staging, census: census)
            } catch {
                throw MediaPreparationFailure(error)
            }
            do {
                return .staged(try LocationGate.admit(staged, as: .picture), size)
            } catch {
                staged.remove()
                Log.media.error("a video's poster was left out: the location check did not admit it")
                return .unavailable(.renderingFailed)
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
    /// A location was found in the picture, video or recording and no way of writing it removed it, so it is not sent.
    case locationNotRemovable(LocatedMedia)
    /// The file's container is not one the location check reads, and no way of writing it made one that is, so it is
    /// not sent.
    case locationNotCheckable(LocatedMedia)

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

/// What a file whose location could not be removed is, for the sentence that says so.
package enum LocatedMedia: Sendable, Equatable {
    /// A picture.
    case picture
    /// A video.
    case video
    /// A sound recording.
    case recording
    /// Any other file whose bytes are a picture's, a video's or a recording's.
    case file
}

/// A file staged without location, its type and the name it is sent under.
private struct CleanMedia {
    /// The staged file.
    let content: CheckedCiphertext
    /// Its type (the export's when one was made).
    let type: SniffedType
    /// Its name.
    let name: SafeFileName
}

/// What `LocationGate` made of one staged file.
private enum Admission {
    /// Admitted.
    case admitted(CheckedCiphertext)
    /// Refused (and deleted).
    case refused(Refusal)
}

/// A refusal, by whether a location was found.
private struct Refusal {
    /// Whether a location was found, rather than metadata the check cannot read.
    let found: Bool
    /// Whether the file holds a track of words (text, chapters, subtitles, captions).
    let holdsWords: Bool
}
