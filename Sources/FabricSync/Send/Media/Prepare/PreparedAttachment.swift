package import FabricAPI
package import FabricProtocol
internal import Foundation

/// A file made ready for a send command (ES 1.5.7, AA 7.7, CR-W12-60): what `AttachmentPreparer` returns for images and
/// files, and what the interface's `MediaSends` maps FabricMedia's video and audio plan into, so the interface and the
/// agent hand DC's attachment send one shape and build one message content (`AttachmentContent`, Law 18).
///
/// The file and its thumbnail exist only as staged ciphertext under random names (`StagedUpload`). Whether the upload
/// becomes an encrypted attachment is DC's decision with the event's one encryption decision (C94).
package struct PreparedAttachment: Sendable, Equatable {
    /// The file, staged as ciphertext.
    package let content: StagedUpload
    /// The message kind, from content sniffing.
    package let kind: AttachmentKind
    /// The sniffed MIME type.
    package let mimeType: MIMEType
    /// The exact plaintext byte count (equal to the ciphertext's: AES-CTR adds nothing).
    package let size: ByteCount
    /// The post-orientation integer size of images and video.
    package let geometry: AttachmentGeometry
    /// The duration of audio and video.
    package let duration: AttachmentDuration
    /// The thumbnail, or why there is none; never changes `kind` (C91).
    package let thumbnail: PreparedAttachmentThumbnail
    /// The safe leaf name sent as the body and the upload's file name.
    package let name: SafeFileName

    /// A prepared attachment.
    package init(
        content: StagedUpload, kind: AttachmentKind, mimeType: MIMEType, size: ByteCount, geometry: AttachmentGeometry,
        duration: AttachmentDuration, thumbnail: PreparedAttachmentThumbnail, name: SafeFileName
    ) {
        self.content = content
        self.kind = kind
        self.mimeType = mimeType
        self.size = size
        self.geometry = geometry
        self.duration = duration
        self.thumbnail = thumbnail
        self.name = name
    }

    /// The staged files as DC's send command carries them.
    package var files: MediaFiles {
        switch thumbnail {
        case .staged(let upload, _): MediaFiles(file: content, thumbnail: upload)
        case .unavailable: MediaFiles(file: content, thumbnail: nil)
        }
    }
}

/// A prepared attachment's thumbnail.
package enum PreparedAttachmentThumbnail: Sendable, Equatable {
    /// Staged JPEG ciphertext with its own key and IV, and its integer size.
    case staged(StagedUpload, PixelSize)
    /// Not generated; the message keeps its kind.
    case unavailable(ThumbnailUnavailable)
}

extension StagedUpload {
    /// DC's record of a file the staging writer staged (CR-W12-60): its random leaf name, its size, the plaintext's MIME
    /// type and its key. The one initialiser from staging output, and it takes only what `LocationGate` admitted, so
    /// every preparer stages through one writer, every staged file is checked for a location before a send can carry it
    /// (ES 1.5.7), and DC gets one shape. (`init(name:size:mimeType:encryption:)` rebuilds a record read back from the
    /// store.)
    package init(_ checked: CheckedCiphertext, mimeType: MIMEType) throws(StagedNameError) {
        let staged = checked.staged
        try self.init(
            name: staged.file.url.lastPathComponent, size: Int64(clamping: staged.file.byteCount), mimeType: mimeType.rawValue,
            encryption: staged.encryption)
    }
}
