package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import Foundation

/// Makes a user-chosen file ready for a send command, off the main actor, before the command exists
/// (ES 1.5.7, C91).
///
/// It sniffs the kind and type from the bytes, computes the post-orientation size, checks the size against
/// the server's upload limit (so the composer says "too large" before any command), rewrites still images
/// without GPS metadata (losslessly, into memory up to 64 MiB or a `0600` temporary file deleted when staging
/// ends), keeps animated images byte for byte (MEDIA-11), renders a JPEG thumbnail of at most 800 × 600 at
/// quality 0.8 unless it would not be smaller, and stages the file and the thumbnail as ciphertext with fresh
/// keys under random names. No plaintext copy is written to `staging/`, the cache or any other Fabric storage
/// (attack R2-NOTIFICATIONS-17). Whether the upload is an encrypted attachment is DC's decision (C94).
///
/// ```swift
/// let preparer = MediaPreparer(staging: paths.account(key).stagingFolder, temporary: .current, mediaConfig: facts.mediaConfig)
/// let plan = try await preparer.prepare(chosenFile, name: chosenFile.lastPathComponent)
/// ```
package struct MediaPreparer: Sendable {
    /// `accounts/<key>/staging/`, created when missing but never with the account directory.
    package let staging: AccountFolder
    /// Where the GPS-free copy of a large image lives while it is staged.
    package let temporary: TemporaryPlaintextArea
    /// The server's media configuration (`m.upload.size`).
    package let mediaConfig: Knowledge<MediaConfig>
    /// Where staging counts its cipher chunks and open files, and the preparer the GPS-free copy of an image it holds
    /// in memory (`media.preparedImage`, backbone 6.4).
    private let census: ResourceCensus

    /// A preparer staging into `staging`, counting in `census`.
    package init(
        staging: AccountFolder, temporary: TemporaryPlaintextArea, mediaConfig: Knowledge<MediaConfig>,
        census: ResourceCensus = .standalone()
    ) {
        self.staging = staging
        self.temporary = temporary
        self.mediaConfig = mediaConfig
        self.census = census
    }

    /// The plan of sending the file at `source`, named `name` by the user's system (an untrusted leaf name).
    /// The upload limit is checked against the bytes that will be staged before any is, and a preparation
    /// that fails leaves nothing it staged behind in `staging/`.
    @concurrent
    package func prepare(_ source: URL, name: String) async throws(MediaPreparationFailure) -> MediaPlan {
        let originalSize = try Self.size(of: source)
        try checkLimit(originalSize)
        let sniffed = await MediaSniffer.sniff(source)
        let mimeType = try Self.mimeType(sniffed.type)
        let fileName = SafeFileName(untrusted: name, sniffedExtension: sniffed.type.pathExtension)
        switch sniffed {
        case .image(let image):
            let plaintext = try plaintext(of: source, image: image, size: originalSize)
            defer { plaintext.close() }
            let copy = census.heldBytes(CensusName("media.preparedImage"))
            copy.hold(plaintext.bytesInMemory)
            defer { copy.release(plaintext.bytesInMemory) }
            let size = try Self.byteCount(UInt64(clamping: plaintext.source.byteCount))
            try checkLimit(size.value)
            let rendered = ImageRewriter.thumbnail(ofImage: plaintext.input, originalBytes: size.value)
            let content = try StagingWriter.stage(plaintext.source, in: staging, census: census)
            return try Self.completing(content) { () throws(MediaPreparationFailure) in
                MediaPlan(
                    content: content, kind: .image, mimeType: mimeType, size: size, geometry: image.geometry, duration: .none,
                    thumbnail: try stage(rendered), name: fileName)
            }
        case .video(let video):
            let rendered = await ImageRewriter.thumbnail(ofVideo: source, originalBytes: originalSize)
            let content = try stageFile(source)
            return try Self.completing(content) { () throws(MediaPreparationFailure) in
                MediaPlan(
                    content: content, kind: .video, mimeType: mimeType, size: try Self.byteCount(content.file.byteCount),
                    geometry: video.geometry, duration: video.duration, thumbnail: try stage(rendered), name: fileName)
            }
        case .audio(let audio):
            let content = try stageFile(source)
            return try Self.completing(content) { () throws(MediaPreparationFailure) in
                MediaPlan(
                    content: content, kind: .audio, mimeType: mimeType, size: try Self.byteCount(content.file.byteCount),
                    geometry: .none, duration: audio.duration, thumbnail: .unavailable(.notApplicable), name: fileName)
            }
        case .file:
            let content = try stageFile(source)
            return try Self.completing(content) { () throws(MediaPreparationFailure) in
                MediaPlan(
                    content: content, kind: .file, mimeType: mimeType, size: try Self.byteCount(content.file.byteCount),
                    geometry: .none, duration: .none, thumbnail: .unavailable(.notApplicable), name: fileName)
            }
        }
    }

    /// Finishes a plan around the already staged `content`, deleting `content` when finishing throws (a
    /// thumbnail that cannot be staged on a full disk, for one). No intent references the file yet and DC 22
    /// deletes staged files only together with their intent, so without this a failed preparation would
    /// leave its ciphertext in `staging/` for good. A thumbnail that fails to stage removes its own partial
    /// file, and it is the last step, so `content` is the only file left to delete.
    private static func completing(
        _ content: StagedCiphertext, plan: () throws(MediaPreparationFailure) -> MediaPlan
    ) throws(MediaPreparationFailure) -> MediaPlan {
        do {
            return try plan()
        } catch {
            try? FileManager.default.removeItem(at: content.file.url)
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

    /// The plaintext to stage for an image: the original bytes of an animation, a GPS-free copy of a still.
    private func plaintext(of source: URL, image: SniffedImage, size: Int64) throws(MediaPreparationFailure) -> StagingPlaintext {
        switch image.frames {
        case .animated:
            return .original(try Self.fileSource(source), source)
        case .still:
            switch try ImageRewriter.withoutLocation(source, type: image.type, size: size, area: temporary) {
            case .memory(let data): return .memory(data)
            case .file(let file): return .temporary(try Self.fileSource(file.url), file)
            }
        }
    }

    /// Stages the file at `source` as it is.
    private func stageFile(_ source: URL) throws(MediaPreparationFailure) -> StagedCiphertext {
        try StagingWriter.stage(try Self.fileSource(source), in: staging, census: census)
    }

    /// Stages a rendered thumbnail with its own key and IV.
    private func stage(_ rendered: RenderedThumbnail) throws(MediaPreparationFailure) -> PreparedThumbnail {
        switch rendered {
        case .rendered(let data, let size):
            return .staged(try StagingWriter.stage(MemoryByteSource(data: data), in: staging, census: census), size)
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

    /// A byte source over the file at `url`.
    private static func fileSource(_ url: URL) throws(MediaPreparationFailure) -> FileByteSource {
        do {
            return try FileByteSource(url: url)
        } catch {
            throw .unreadable
        }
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

/// The plaintext an image is staged from.
private enum StagingPlaintext {
    /// The original file (animations).
    case original(FileByteSource, URL)
    /// A GPS-free copy in memory.
    case memory(Data)
    /// A GPS-free copy in a temporary file.
    case temporary(FileByteSource, TemporaryPlaintext)

    /// The bytes as a source for the cipher.
    var source: any JSONByteSource {
        switch self {
        case .original(let source, _), .temporary(let source, _): source
        case .memory(let data): MemoryByteSource(data: data)
        }
    }

    /// The bytes as an input for the thumbnail.
    var input: ImageInput {
        switch self {
        case .original(_, let url): .file(url)
        case .memory(let data): .data(data)
        case .temporary(_, let file): .file(file.url)
        }
    }

    /// The bytes this plaintext holds in memory: the copy's size for a copy in memory, none for a file.
    var bytesInMemory: Int {
        switch self {
        case .original, .temporary: 0
        case .memory(let data): data.count
        }
    }

    /// Deletes a temporary copy.
    func close() {
        switch self {
        case .original, .memory: break
        case .temporary(_, let file): file.close()
        }
    }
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
}
