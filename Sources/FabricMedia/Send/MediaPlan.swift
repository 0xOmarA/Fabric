package import FabricAPI
package import FabricProtocol

/// A user-chosen video or audio file made ready for a send command (ES 1.5.7); `MediaPreparer` builds it in the producing
/// process before the command is submitted, the interface's `MediaSends` maps it into FabricSync's `PreparedAttachment`,
/// and DC's send command carries that in its sealed payload (DC 12.5). Images and other files are prepared by FabricSync's
/// `AttachmentPreparer` (CR-W12-60).
///
/// The file and its thumbnail exist only as staged ciphertext under random names. Whether the upload becomes
/// an encrypted attachment is not decided here: DC's send decides it with the event's one encryption decision
/// (C94), uploading the ciphertext as it is for an encrypted room and decrypting it for an unencrypted one.
package struct MediaPlan: Sendable, Equatable {
    /// The file staged as ciphertext under `accounts/<key>/staging/` with a random name, admitted by `LocationGate`.
    package let content: CheckedCiphertext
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
    package let thumbnail: PreparedThumbnail
    /// The safe leaf name sent as the body and the upload's file name.
    package let name: SafeFileName

    /// A plan.
    package init(
        content: CheckedCiphertext, kind: AttachmentKind, mimeType: MIMEType, size: ByteCount, geometry: AttachmentGeometry,
        duration: AttachmentDuration, thumbnail: PreparedThumbnail, name: SafeFileName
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
}

/// A thumbnail outcome.
package enum PreparedThumbnail: Sendable, Equatable {
    /// Staged JPEG ciphertext with its own key and IV, admitted by `LocationGate`, and its integer size.
    case staged(CheckedCiphertext, PixelSize)
    /// Not generated; the message keeps its kind.
    case unavailable(ThumbnailUnavailable)
}
