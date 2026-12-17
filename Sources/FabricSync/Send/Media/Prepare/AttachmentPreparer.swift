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

/// Prepare a selected file outside the writer. Rewrite images directly into ciphertext,
/// check the actual output for location metadata and discard failed attempts. The sender
/// handles audio and video separately before falling back to prepareFile.
package struct AttachmentPreparer: Sendable {
    /// `accounts/<key>/staging/`, created when missing but never with the account directory.
    package let staging: AccountFolder
    /// The server's media configuration (`m.upload.size`).
    package let mediaConfig: Knowledge<MediaConfig>
    /// The ways a picture is written, each checked for a location before it is kept.
    private let writes: PictureWrites

    package init(
        staging: AccountFolder, mediaConfig: Knowledge<MediaConfig>,
        writes: PictureWrites = .standard
    ) {
        self.staging = staging
        self.mediaConfig = mediaConfig
        self.writes = writes
    }

    /// The prepared image at `url`, named `name` by its sender (an untrusted leaf name), or `.notAnImage`.
    /// Hand the caller the oriented pixels already decoded for the thumbnail once staging succeeds.
    @concurrent
    package func prepare(
        _ url: URL, name: String, preview: (@Sendable (CGImage) -> Void)? = nil
    ) async throws(AttachmentPreparationFailure) -> ImagePreparation {
        try checkLimit(of: url)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw .unreadable }
        guard let image = ImageSniffer.sniff(source) else {
            return .notAnImage
        }
        let mimeType = try image.type.mimeType
        let fileName = SafeFileName(untrusted: name, sniffedExtension: image.type.pathExtension)
        let content = try stage(image, source: source, url: url)
        do throws(AttachmentPreparationFailure) {
            let size = try Self.byteCount(content.byteCount)
            try checkLimit(size.value)
            var picture: CGImage?
            let rendered = ImageRewriter.thumbnail(
                of: source, image: image, originalBytes: size.value
            ) { if preview != nil { picture = $0 } }
            let prepared = PreparedAttachment(
                content: try Self.upload(content, mimeType: mimeType), kind: .image, mimeType: mimeType, size: size,
                geometry: image.geometry, duration: .none, thumbnail: try stage(rendered), name: fileName)
            if let picture { preview?(picture) }
            return .prepared(prepared)
        } catch {
            content.remove()
            throw error
        }
    }

    /// A generic file still has to pass the location check on its bytes, regardless of its extension.
    @concurrent
    package func prepareFile(_ url: URL, name: String) async throws(AttachmentPreparationFailure) -> PreparedAttachment {
        try checkLimit(of: url)
        let type = FileType(uniformType: UTType(filenameExtension: url.pathExtension))
        let mimeType = try type.mimeType
        let content = try ciphertext(of: try Self.fileSource(url))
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
            content.remove()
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
    /// (`locationNotRemovable`), never sent as it is.
    private func stage(_ image: SniffedImage, source: CGImageSource, url: URL) throws(AttachmentPreparationFailure) -> CheckedCiphertext {
        let ways =
            switch image.frames {
            case .still: writes.still
            case .animated: writes.frames
            }
        var refused: [PictureWrite] = []
        var anyWritten = false
        var found = false
        for way in ways {
            guard let candidate = try write(way, of: image, source: source, url: url) else {
                continue
            }
            anyWritten = true
            do {
                let checked = try LocationGate.admit(candidate, as: .picture)
                if !refused.isEmpty {
                    Log.media.notice("a picture was written \(cases: way) after \(refused.count, privacy: .public) other ways kept a location")
                }
                return checked
            } catch {
                candidate.remove()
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

    private func write(
        _ way: PictureWrite, of image: SniffedImage, source: CGImageSource, url: URL
    ) throws(AttachmentPreparationFailure) -> StagedCiphertext? {
        if way == .original {
            return try ciphertext(of: try Self.fileSource(url))
        }
        var stream: StagingStream
        do {
            stream = try StagingStream(in: staging)
        } catch {
            throw AttachmentPreparationFailure(error)
        }
        if way == .strippedContainer {
            let stripped: Bool
            do throws(AttachmentPreparationFailure) {
                stripped = try ContainerStrip.strip(try Self.fileSource(url), orientation: image.orientation, into: &stream)
            } catch {
                stream.discard()
                throw error
            }
            guard stripped else {
                stream.discard()
                return nil
            }
            do {
                return try stream.finish()
            } catch {
                throw AttachmentPreparationFailure(error)
            }
        }
        let sink = EncryptingSink(stream)
        let written: Bool
        do throws(AttachmentPreparationFailure) {
            written = try ImageRewriter.write(way, of: source, type: image.type.identifier, into: sink)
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
            return try sink.stream.finish()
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
    private func checkLimit(of url: URL) throws(AttachmentPreparationFailure) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw .unreadable }
        try checkLimit(Int64(size))
    }

    private func checkLimit(_ bytes: Int64) throws(AttachmentPreparationFailure) {
        guard case .known(let config) = mediaConfig, let limit = config.uploadSize, bytes > limit else {
            return
        }
        throw .tooLarge(limit: limit)
    }

    /// `source` staged through FabricAPI's writer.
    private func ciphertext(of source: some JSONByteSource) throws(AttachmentPreparationFailure) -> StagedCiphertext {
        do {
            return try StagingWriter.stage(source, in: staging)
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

/// An image, or a file to be handled by another preparer.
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
    /// The resulting picture still contained a location.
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

    package init(_ failure: StagingFailure) {
        switch failure {
        case .cipher: self = .cipher
        case .unreadable: self = .unreadable
        case .full: self = .full
        case .io: self = .io
        }
    }
}
