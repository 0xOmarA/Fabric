package import FabricAPI
package import FabricCrypto
package import FabricProtocol

/// A user-chosen file made ready for a send command (ES 1.5.7); `MediaPreparer` builds it in the producing
/// process before the command is submitted, and DC's send command carries it in its sealed payload (DC 12.5).
///
/// The file and its thumbnail exist only as staged ciphertext under random names. Whether the upload becomes
/// an encrypted attachment is not decided here: DC's send decides it with the event's one encryption decision
/// (C94), uploading the ciphertext as it is for an encrypted room and decrypting it for an unencrypted one.
package struct MediaPlan: Sendable, Equatable {
    /// The file staged as ciphertext under `accounts/<key>/staging/` with a random name.
    package let content: StagedCiphertext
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
        content: StagedCiphertext, kind: AttachmentKind, mimeType: MIMEType, size: ByteCount, geometry: AttachmentGeometry,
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

/// A staged file that exists on disk only as `AttachmentCipher` output (EI 1.29).
package struct StagedCiphertext: Sendable, Equatable {
    /// The ciphertext file, named by 16 random bytes: no content address, so a name reveals nothing.
    package let file: StagedFile
    /// Key, IV and ciphertext SHA-256 (`EncryptedFile` without `url`); sealed wherever it is persisted.
    package let encryption: AttachmentEncryption

    /// A staged ciphertext.
    package init(file: StagedFile, encryption: AttachmentEncryption) {
        self.file = file
        self.encryption = encryption
    }
}

/// The message kind of an attachment, chosen by content sniffing.
package enum AttachmentKind: Sendable, Hashable {
    /// `m.image`.
    case image
    /// `m.video`.
    case video
    /// `m.audio`.
    case audio
    /// `m.file`.
    case file
}

/// The integer, post-orientation size of an image or video.
package enum AttachmentGeometry: Sendable, Hashable {
    /// The size as it is displayed.
    case pixels(PixelSize)
    /// Not an image or video, or a size outside `PixelSize.sideRange`.
    case none
}

/// The duration of audio or video.
package enum AttachmentDuration: Sendable, Hashable {
    /// Measured from the file.
    case measured(MediaDuration)
    /// Not audio or video, or not measurable.
    case none
}

extension AttachmentDuration {
    /// The duration of a track AVFoundation reported in seconds, or `.none` when it could not be loaded
    /// (`nil`) or is not a whole number of milliseconds within `MediaDuration`'s range (an indefinite time is
    /// NaN). A failed load is never a measured zero, which a send would declare as `info.duration: 0`.
    package init(loadedSeconds: Double?) {
        self =
            loadedSeconds
            .flatMap { Int64(exactly: ($0 * 1_000).rounded()) }
            .flatMap { try? MediaDuration(milliseconds: $0) }
            .map(Self.measured) ?? .none
    }
}

/// A thumbnail outcome.
package enum PreparedThumbnail: Sendable, Equatable {
    /// Staged JPEG ciphertext with its own key and IV, and its integer size.
    case staged(StagedCiphertext, PixelSize)
    /// Not generated; the message keeps its kind.
    case unavailable(ThumbnailUnavailable)
}

/// Why an attachment has no thumbnail.
package enum ThumbnailUnavailable: Sendable, Hashable {
    /// Audio and files have none.
    case notApplicable
    /// The thumbnail would not be smaller than the file itself.
    case notSmaller
    /// ImageIO or AVFoundation could not render one.
    case renderingFailed
}
