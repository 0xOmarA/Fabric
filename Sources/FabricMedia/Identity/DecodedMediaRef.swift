package import CoreGraphics
package import FabricProtocol

/// What a ready resource offers the views that asked for it (`MediaFetchState.ready`, ES 1.5.2).
///
/// An image is decoded at the size the view asked for, never at full resolution (MEM-11); bytes that are
/// not shown as an image (video, audio, files, or a request for the file itself) are only made available
/// locally, and `MediaRepository.open(_:)` turns them into a file another framework may read.
package enum DecodedMediaRef: Sendable, Equatable {
    /// A still image decoded at display size.
    case still(DecodedImage)
    /// An image with more than one frame (MEDIA-11): its first frame for the cell, and the frames on demand
    /// while `AnimationPolicy` allows playback.
    case animated(AnimatedImage)
    /// The bytes are in the cache; nothing was decoded.
    case file(CachedMedia)

    /// Two references are equal when they show the same decode: the same `CGImage` instance, the same
    /// animation, or the same cached file.
    package static func == (lhs: DecodedMediaRef, rhs: DecodedMediaRef) -> Bool {
        switch (lhs, rhs) {
        case (.still(let left), .still(let right)): left == right
        case (.animated(let left), .animated(let right)): left === right
        case (.file(let left), .file(let right)): left == right
        case (.still, _), (.animated, _), (.file, _): false
        }
    }
}

/// One image decoded by ImageIO at display size, with orientation applied.
///
/// The cost is what the image occupies in memory (`bytesPerRow × height`), which is what
/// `DecodedImageCache` budgets (ES 1.5.3).
package struct DecodedImage: Sendable, Equatable {
    /// The decoded pixels.
    package let image: CGImage
    /// Its size in pixels after orientation, which the timeline compares with its reservation (C93).
    package let pixelSize: PixelSize

    /// An image whose size is read from `image`; `nil` when a side is outside `PixelSize.sideRange`.
    package init?(image: CGImage) {
        guard let size = try? PixelSize(width: image.width, height: image.height) else {
            return nil
        }
        self.image = image
        pixelSize = size
    }

    /// The bytes the decoded pixels occupy.
    package var cost: Int {
        image.bytesPerRow.multipliedReportingOverflow(by: image.height).partialValue
    }

    /// Equal when they are the same decode (the same `CGImage` instance).
    package static func == (lhs: DecodedImage, rhs: DecodedImage) -> Bool {
        lhs.image === rhs.image
    }
}

/// A resource whose bytes are in the disk cache, exactly as served.
package struct CachedMedia: Sendable, Equatable {
    /// The resource.
    package let key: MediaResourceKey
    /// The cached file.
    package let file: CachedFile

    /// The cached bytes of `key`.
    package init(key: MediaResourceKey, file: CachedFile) {
        self.key = key
        self.file = file
    }
}
