package import CoreGraphics
package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import Foundation
internal import ImageIO
internal import UniformTypeIdentifiers
internal import os

/// Makes a file ready for a send command before the command exists (ES 1.5.7, AA 7.7, CR-W12-60): the part of the
/// preparation that needs no AVFoundation, below G3 so the interface and the agent share it (Law 18).
///
/// For an image it sniffs the type and the post-orientation size from the bytes, checks the size against the server's
/// upload limit, rewrites a still image without its location (GPS and place names) straight into staged ciphertext
/// through an encrypting consumer, keeps an animated image byte for byte (MEDIA-11) when it carries no location, checks
/// every staged picture for a location by reading it back (`LocationCheck`) and refuses one that keeps it, and renders a JPEG thumbnail of at most 800 × 600 at
/// quality 0.8 unless it would not be smaller. A file that is not an image comes back `.notAnImage`: the interface then
/// asks FabricMedia's `MediaPreparer` whether it is video or audio, and sends anything else through `prepareFile`, as the
/// agent does at once.
///
/// The source is the user's plaintext file (the interface) or a file already staged as ciphertext (the agent, whose
/// bridge transfer encrypts as it arrives). Staged ciphertext is read through a decrypting data provider after its hash
/// is checked, so no plaintext of it ever reaches disk; a still image's rewrite replaces it, and the original's staged
/// file is deleted once the rewrite is staged. A source the preparation does not take (it failed, or the file is not an
/// image) is left where it was for its owner to delete. A failed preparation leaves nothing it staged itself.
///
/// ```swift
/// let preparer = AttachmentPreparer(staging: paths.account(key).stagingFolder, mediaConfig: facts.mediaConfig)
/// switch try await preparer.prepare(.file(url), name: url.lastPathComponent, budget: .interface) { ... }
/// ```
package struct AttachmentPreparer: Sendable {
    /// `accounts/<key>/staging/`, created when missing but never with the account directory.
    package let staging: AccountFolder
    /// The server's media configuration (`m.upload.size`).
    package let mediaConfig: Knowledge<MediaConfig>
    /// Told of every thumbnail decode before ImageIO runs it (AA 7.7's footprint bound is a property of these).
    package let decodes: any ThumbnailDecodeObserver
    /// Where staging counts its cipher chunks and open files (backbone 6.4): a still image's rewrite streams into the
    /// staged file, so no in-memory copy of it is held to count.
    private let census: ResourceCensus
    /// The ways a picture is written, each checked for a location before it is kept.
    private let writes: PictureWrites

    /// A preparer staging into `staging`, reporting its thumbnail decodes to `decodes`, counting its staging in
    /// `census` and writing pictures as `writes` says.
    package init(
        staging: AccountFolder, mediaConfig: Knowledge<MediaConfig>, decodes: any ThumbnailDecodeObserver = LoggedThumbnailDecodes(),
        census: ResourceCensus = .standalone(), writes: PictureWrites = .standard
    ) {
        self.staging = staging
        self.mediaConfig = mediaConfig
        self.decodes = decodes
        self.census = census
        self.writes = writes
    }

    /// The prepared image of `source`, named `name` by its sender (an untrusted leaf name), or `.notAnImage`.
    /// Hand the caller the oriented pixels already decoded for the thumbnail once staging succeeds.
    @concurrent
    package func prepare(
        _ source: PreparationSource, name: String, budget: PreparationBudget, preview: (@Sendable (CGImage) -> Void)? = nil
    ) async throws(AttachmentPreparationFailure) -> ImagePreparation {
        try checkLimit(try source.byteCount)
        let opened = try OpenedSource(source)
        guard let image = ImageSniffer.sniff(opened.imageSource) else {
            return .notAnImage
        }
        let mimeType = try image.type.mimeType
        let fileName = SafeFileName(untrusted: name, sniffedExtension: image.type.pathExtension)
        let content = try stage(image, of: opened, budget: budget)
        do throws(AttachmentPreparationFailure) {
            let size = try Self.byteCount(content.byteCount)
            try checkLimit(size.value)
            var picture: CGImage?
            let rendered = ImageRewriter.thumbnail(
                of: opened.imageSource, image: image, budget: budget, decodes: decodes, originalBytes: size.value
            ) { if preview != nil { picture = $0 } }
            let prepared = PreparedAttachment(
                content: try Self.upload(content, mimeType: mimeType), kind: .image, mimeType: mimeType, size: size,
                geometry: image.geometry, duration: .none, thumbnail: try stage(rendered), name: fileName)
            if case .staged(let original) = source, original.file.url != content.staged.file.url {
                original.remove()
            }
            if let picture { preview?(picture) }
            return .prepared(prepared)
        } catch {
            if case .staged(let original) = source, original.file.url == content.staged.file.url {
                throw error
            }
            content.remove()
            throw error
        }
    }

    /// `source` as an `m.file`: the user's file staged as it is, typed by its name's extension (ES 1.5.7, files that are
    /// neither images nor audio-visual media), or a staged file taken as it is, typed by its byte signature (AA 7.7: an
    /// agent's video or audio goes as `m.file` too). Like every staged file it is sent only through `LocationGate`: a
    /// file whose bytes are a picture, a video or a recording is checked for a location and refused when it keeps one
    /// (`locationNotRemovable`) or holds metadata the check cannot read (`locationNotCheckable`); an agent cannot
    /// export a video without its location, so its located video is refused.
    @concurrent
    package func prepareFile(_ source: PreparationSource, name: String) async throws(AttachmentPreparationFailure) -> PreparedAttachment {
        try checkLimit(try source.byteCount)
        let type: FileType
        let content: StagedCiphertext
        switch source {
        case .file(let url):
            type = FileType(uniformType: UTType(filenameExtension: url.pathExtension))
            content = try ciphertext(of: try Self.fileSource(url))
        case .staged(let staged):
            let opened = try OpenedSource(source)
            type = FileType(signature: ByteSignatures.mimeText(of: try opened.prefix(ByteSignatures.prefixLength)))
            content = staged
        }
        let mimeType = try type.mimeType
        do throws(AttachmentPreparationFailure) {
            let checked: CheckedCiphertext
            do {
                checked = try LocationGate.admit(content, as: .file)
            } catch {
                throw AttachmentPreparationFailure(error)
            }
            return PreparedAttachment(
                content: try Self.upload(checked, mimeType: mimeType), kind: .file, mimeType: mimeType,
                size: try Self.byteCount(content.file.byteCount), geometry: .none, duration: .none, thumbnail: .unavailable(.notApplicable),
                name: SafeFileName(untrusted: name, sniffedExtension: type.pathExtension))
        } catch {
            if case .file = source {
                content.remove()
            }
            throw error
        }
    }

    /// Deletes a staged file of a prepared attachment the caller does not send (a room photo's thumbnail, a photo whose
    /// command could not be recorded): no intent references it, and DC 22 deletes staged files only with their intent.
    package func remove(_ upload: StagedUpload) {
        try? FileManager.default.removeItem(at: upload.url(in: staging.url))
    }

    /// The staged bytes of `image` that carry no location: each of `writes`' ways for its frames in turn, the staged
    /// result decrypted and read by `LocationCheck` (not by ImageIO, which wrote it) before it is kept. A result that
    /// still carries a location is deleted and the next way tried; when none is clean the picture is refused
    /// (`locationNotRemovable`), never sent as it is. A way the budget does not allow is skipped.
    private func stage(_ image: SniffedImage, of opened: OpenedSource, budget: PreparationBudget) throws(AttachmentPreparationFailure) -> CheckedCiphertext {
        let ways =
            switch image.frames {
            case .still: writes.still
            case .animated: writes.frames
            }
        var refused: [PictureWrite] = []
        var anyWritten = false
        var found = false
        for way in ways where !way.reencodes || budget.allowsReencoding(pixels: image.facts.pixels) {
            guard let candidate = try write(way, of: image, from: opened) else {
                continue
            }
            anyWritten = true
            do {
                let checked = try LocationGate.admit(candidate.staged, as: .picture)
                if !refused.isEmpty {
                    Log.media.notice("a picture was written \(cases: way) after \(refused.count, privacy: .public) other ways kept a location")
                }
                return checked
            } catch {
                if !candidate.isSource {
                    candidate.staged.remove()
                }
                switch error {
                case .found: found = true
                case .unreadable: break
                case .file: throw AttachmentPreparationFailure(error)
                }
                refused.append(way)
            }
        }
        guard anyWritten else {
            throw .locationNotCheckable
        }
        Log.media.error("a picture was not sent: each of the \(refused.count, privacy: .public) ways tried kept a location")
        throw found ? .locationNotRemovable : .locationNotCheckable
    }

    /// `image` written `way` into a new staged file (or, for `.original` from staged ciphertext, that ciphertext itself),
    /// or nil when ImageIO refused that way.
    private func write(_ way: PictureWrite, of image: SniffedImage, from opened: OpenedSource) throws(AttachmentPreparationFailure) -> Candidate? {
        if way == .original {
            switch opened.source {
            case .file(let url): return Candidate(staged: try ciphertext(of: try Self.fileSource(url)), isSource: false)
            case .staged(let staged): return Candidate(staged: staged, isSource: true)
            }
        }
        var stream: StagingStream
        do {
            stream = try StagingStream(in: staging, census: census)
        } catch {
            throw AttachmentPreparationFailure(error)
        }
        if way == .strippedContainer {
            let stripped: Bool
            do throws(AttachmentPreparationFailure) {
                stripped = try ContainerStrip.strip(try opened.bytes(), orientation: image.orientation, into: &stream)
            } catch {
                stream.discard()
                throw error
            }
            guard stripped else {
                stream.discard()
                return nil
            }
            do {
                return Candidate(staged: try stream.finish(), isSource: false)
            } catch {
                throw AttachmentPreparationFailure(error)
            }
        }
        let sink = EncryptingSink(stream)
        let written: Bool
        do throws(AttachmentPreparationFailure) {
            written = try ImageRewriter.write(way, of: opened.imageSource, type: image.type.identifier, into: sink)
        } catch {
            var abandoned = sink.stream
            abandoned.discard()
            throw error
        }
        guard written else {
            var abandoned = sink.stream
            abandoned.discard()
            return nil
        }
        do {
            return Candidate(staged: try sink.stream.finish(), isSource: false)
        } catch {
            throw AttachmentPreparationFailure(error)
        }
    }

    /// Stages a rendered thumbnail with its own key and IV.
    private func stage(_ rendered: RenderedThumbnail) throws(AttachmentPreparationFailure) -> PreparedAttachmentThumbnail {
        switch rendered {
        case .rendered(let data, let size):
            let staged = try ciphertext(of: MemoryByteSource(data: data))
            let checked: CheckedCiphertext
            do {
                checked = try LocationGate.admit(staged, as: .picture)
            } catch {
                staged.remove()
                Log.media.error("a thumbnail was left out: the location check did not admit it")
                return .unavailable(.renderingFailed)
            }
            do throws(AttachmentPreparationFailure) {
                return .staged(try Self.upload(checked, mimeType: try FileType(uniformType: .jpeg).mimeType), size)
            } catch {
                checked.remove()
                throw error
            }
        case .unavailable(let reason):
            return .unavailable(reason)
        }
    }

    /// Fails with `.tooLarge` when `bytes` exceed the server's stated upload limit.
    private func checkLimit(_ bytes: Int64) throws(AttachmentPreparationFailure) {
        guard case .known(let config) = mediaConfig, let limit = config.uploadSize, bytes > limit else {
            return
        }
        throw .tooLarge(limit: limit)
    }

    /// `source` staged through FabricAPI's writer, counted in the preparer's census.
    private func ciphertext(of source: some JSONByteSource) throws(AttachmentPreparationFailure) -> StagedCiphertext {
        do {
            return try StagingWriter.stage(source, in: staging, census: census)
        } catch {
            throw AttachmentPreparationFailure(error)
        }
    }

    /// DC's record of a staged file; its random leaf name is always one.
    private static func upload(_ checked: CheckedCiphertext, mimeType: MIMEType) throws(AttachmentPreparationFailure) -> StagedUpload {
        do {
            return try StagedUpload(checked, mimeType: mimeType)
        } catch {
            throw .unreadable
        }
    }

    /// A byte source over the file at `url`.
    private static func fileSource(_ url: URL) throws(AttachmentPreparationFailure) -> FileByteSource {
        do {
            return try FileByteSource(url: url)
        } catch {
            throw .unreadable
        }
    }

    /// A staged size as a byte count.
    private static func byteCount(_ bytes: UInt64) throws(AttachmentPreparationFailure) -> ByteCount {
        do {
            return try ByteCount(Int64(clamping: bytes))
        } catch {
            throw .tooLarge(limit: ByteCount.maximum)
        }
    }
}

/// Where a preparation reads from.
package enum PreparationSource: Sendable, Equatable {
    /// The user's plaintext file (the interface).
    case file(URL)
    /// A file already staged as ciphertext (the agent's transfer).
    case staged(StagedCiphertext)

    /// The file's size.
    var byteCount: Int64 {
        get throws(AttachmentPreparationFailure) {
            switch self {
            case .file(let url):
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    throw .unreadable
                }
                return Int64(size)
            case .staged(let staged):
                return Int64(clamping: staged.file.byteCount)
            }
        }
    }
}

/// What the core made of a source.
package enum ImagePreparation: Sendable, Equatable {
    /// An image, staged.
    case prepared(PreparedAttachment)
    /// ImageIO reads no image; nothing was staged.
    case notAnImage
}

/// Why a file could not be prepared.
package enum AttachmentPreparationFailure: Error, Sendable, Equatable {
    /// The file cannot be read, or ImageIO could not write the image.
    case unreadable
    /// The file is larger than the server's upload limit (`m.upload.size`, in bytes).
    case tooLarge(limit: Int64)
    /// No space left on the volume.
    case full
    /// Another file-system failure, or the account directory is gone.
    case io
    /// The attachment cipher failed, or staged ciphertext did not match its hash.
    case cipher
    /// No way of writing the picture left it without a location (or the only ways that would were re-encodes the agent's
    /// budget does not allow, `file_not_prepared(locationNotRemovable)`, AA 7.7); it is never sent with its location.
    case locationNotRemovable
    /// ImageIO reads the picture, but no way of writing it gave a file the location check could read (a format ImageIO
    /// cannot write, metadata the check cannot read); it is not sent.
    case locationNotCheckable

    /// The preparation failure of `LocationGate`'s refusal.
    package init(_ refusal: LocationRefusal) {
        switch refusal {
        case .found: self = .locationNotRemovable
        case .unreadable: self = .locationNotCheckable
        case .file(let failure): self = failure == .hashMismatch ? .cipher : .unreadable
        }
    }

    /// The preparation failure of a staging failure.
    package init(_ failure: StagingFailure) {
        switch failure {
        case .cipher: self = .cipher
        case .unreadable: self = .unreadable
        case .full: self = .full
        case .io: self = .io
        }
    }
}

/// A source opened for ImageIO: the user's file by URL, staged ciphertext through a decrypting provider after its hash
/// matched.
private struct OpenedSource {
    /// The source.
    let source: PreparationSource
    /// ImageIO's view of the plaintext.
    let imageSource: CGImageSource
    /// Staged ciphertext read as plaintext by range (none for a plaintext file).
    private let reader: StagedReader

    /// Opens `source`.
    init(_ source: PreparationSource) throws(AttachmentPreparationFailure) {
        self.source = source
        switch source {
        case .file(let url):
            guard let created = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                throw .unreadable
            }
            imageSource = created
            reader = .plaintextFile(url)
        case .staged(let staged):
            let ranges: AttachmentRangeReader
            do {
                ranges = try AttachmentRangeReader(source: try FileByteSource(url: staged.file.url), encryption: staged.encryption)
            } catch let failure as AttachmentRangeFailure {
                throw failure == .hashMismatch ? .cipher : .unreadable
            } catch {
                throw .unreadable
            }
            guard let provider = CipherDataIsland.provider(ranges), let created = CGImageSourceCreateWithDataProvider(provider, nil) else {
                throw .unreadable
            }
            imageSource = created
            reader = .ciphertext(ranges)
        }
    }

    /// The plaintext as a byte source.
    func bytes() throws(AttachmentPreparationFailure) -> any JSONByteSource {
        switch reader {
        case .plaintextFile(let url):
            do {
                return try FileByteSource(url: url)
            } catch {
                throw .unreadable
            }
        case .ciphertext(let ranges):
            return StagedPlaintext(reader: ranges)
        }
    }

    /// The first `count` plaintext bytes (fewer when the file is shorter).
    func prefix(_ count: Int) throws(AttachmentPreparationFailure) -> [UInt8] {
        switch reader {
        case .plaintextFile(let url):
            do {
                let bytes = try FileByteSource(url: url)
                return try bytes.read(0..<min(count, bytes.byteCount))
            } catch {
                throw .unreadable
            }
        case .ciphertext(let ranges):
            do {
                return try ranges.plaintext(0..<min(count, ranges.byteCount))
            } catch {
                throw .unreadable
            }
        }
    }
}

/// A picture written for sending, before its check.
private struct Candidate {
    /// Its staged file.
    let staged: StagedCiphertext
    /// Whether that file is the preparation's own source (an agent's staged original), which only its owner deletes.
    let isSource: Bool
}

/// Staged ciphertext read as plaintext by range, for `LocationCheck`.
private struct StagedPlaintext: JSONByteSource {
    /// The decrypting reader.
    let reader: AttachmentRangeReader

    /// The plaintext's length.
    var byteCount: Int { reader.byteCount }

    /// The plaintext of `range`.
    func read(_ range: Range<Int>) throws(JSONByteSourceError) -> [UInt8] {
        do {
            return try reader.plaintext(range)
        } catch {
            throw .unreadable(offset: range.lowerBound)
        }
    }
}

/// How an opened source's plaintext is read directly.
private enum StagedReader {
    /// The user's file.
    case plaintextFile(URL)
    /// Staged ciphertext, decrypted by range.
    case ciphertext(AttachmentRangeReader)
}
