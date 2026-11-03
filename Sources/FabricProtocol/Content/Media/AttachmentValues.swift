/// The message kind of an attachment, chosen by content sniffing (ES 1.5.7). It sits in FabricProtocol beside `MIMEType`
/// and `ByteCount` because both halves of a send's preparation use it (CR-W12-60): FabricSync's attachment preparation
/// core for images and files, FabricMedia's preparer for video and audio.
package enum AttachmentKind: Sendable, Hashable {
    /// `m.image`.
    case image
    /// `m.video`.
    case video
    /// `m.audio`.
    case audio
    /// `m.file`.
    case file

    /// The `msgtype` of the kind.
    package var msgtype: String {
        switch self {
        case .image: "m.image"
        case .video: "m.video"
        case .audio: "m.audio"
        case .file: "m.file"
        }
    }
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
    /// The duration of a track AVFoundation reported in seconds, or `.none` when it could not be loaded (`nil`) or is
    /// not a whole number of milliseconds within `MediaDuration`'s range (an indefinite time is NaN). A failed load is
    /// never a measured zero, which a send would declare as `info.duration: 0`.
    package init(loadedSeconds: Double?) {
        self =
            loadedSeconds
            .flatMap { Int64(exactly: ($0 * 1_000).rounded()) }
            .flatMap { try? MediaDuration(milliseconds: $0) }
            .map(Self.measured) ?? .none
    }
}

/// Why an attachment has no thumbnail; its absence never changes the message kind (C91).
package enum ThumbnailUnavailable: Sendable, Hashable {
    /// Audio and files have none.
    case notApplicable
    /// The thumbnail would not be smaller than the file itself.
    case notSmaller
    /// ImageIO or AVFoundation could not render one.
    case renderingFailed
    /// The agent's preparation budget does not decode an image this large in a format ImageIO cannot subsample
    /// (`PreparationBudget.agent`, AA 7.7).
    case overBudget
}
