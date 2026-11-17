package import FabricAPI
package import FabricProtocol

/// The space a media item reserves before its bytes exist, from the event's declared size only (ES 1.5.5,
/// C93), and the one correction a decode may cause.
///
/// The declared size is fitted into 400 × 320 pt without enlarging, with its aspect ratio clamped to
/// 1:4 ... 4:1 (extreme panoramas letterbox), and the box is at least 48 pt on each side while the picture keeps its own
/// size inside it (`DisplayBox.pictureWidth` and `pictureHeight`: a 20 × 16 picture is drawn at 20 × 16 in a 48 × 48
/// box, never enlarged, DESIGN C42); an `invalid` or `absent`
/// declaration reserves 320 × 240 pt. When the decoded image's box differs in aspect from the reservation by
/// more than 2%, the item resizes once to the decoded box through the timeline's anchored update; resizing to
/// that box never asks for another correction, so loading images cannot loop. FabricPresentation's item
/// builder places the box; this type only computes it, so the rule lives in one place.
///
/// ```swift
/// let box = MediaReservation.box(for: info.size)                         // before any byte
/// if case .resize(let corrected) = MediaReservation.correction(of: box, decoded: image.pixelSize) { ... }
/// ```
package enum MediaReservation {
    /// The largest box.
    package static let largest = DisplayBox(width: 400, height: 320)
    /// The box of a missing or unusable declaration.
    package static let fallback = DisplayBox(width: 320, height: 240)
    /// The smallest side.
    package static let smallestSide = 48
    /// The most extreme aspect ratio kept (width to height or height to width).
    package static let extremeAspect = 4.0
    /// The aspect difference above which a decode corrects the reservation.
    package static let correctionThreshold = 0.02

    /// The box an item reserves for `declared`.
    package static func box(for declared: DeclaredSize) -> DisplayBox {
        switch declared {
        case .valid(let size): box(for: size)
        case .invalid, .absent: fallback
        }
    }

    /// The box of an image of `size` pixels, one point per pixel before fitting.
    package static func box(for size: PixelSize) -> DisplayBox {
        let width = Double(size.width)
        let height = Double(size.height)
        let clampedWidth = max(width, height / extremeAspect)
        let clampedHeight = max(height, width / extremeAspect)
        let scale = min(Double(largest.width) / clampedWidth, Double(largest.height) / clampedHeight, 1)
        let pictureWidth = max(Int((clampedWidth * scale).rounded()), 1)
        let pictureHeight = max(Int((clampedHeight * scale).rounded()), 1)
        return DisplayBox(
            width: max(pictureWidth, smallestSide), height: max(pictureHeight, smallestSide), pictureWidth: pictureWidth,
            pictureHeight: pictureHeight)
    }

    /// Whether a decode of `decoded` pixels changes the reservation `box`: only when its own box differs in
    /// aspect by more than 2%.
    package static func correction(of box: DisplayBox, decoded: PixelSize) -> ReservationCorrection {
        let target = Self.box(for: decoded)
        let ratio = target.aspect / box.aspect
        return abs(ratio - 1) > correctionThreshold ? .resize(target) : .keep
    }
}

/// A reserved size in points, and the size of the picture inside it.
package struct DisplayBox: Sendable, Hashable {
    /// The width in points.
    package let width: Int
    /// The height in points.
    package let height: Int
    /// The picture's own width in points: the box's, or less where the box holds a small picture at its smallest side.
    package let pictureWidth: Int
    /// The picture's own height in points.
    package let pictureHeight: Int

    /// A box of `width` × `height` whose picture fills it.
    package init(width: Int, height: Int) {
        self.init(width: width, height: height, pictureWidth: width, pictureHeight: height)
    }

    /// A box of `width` × `height` holding a picture of `pictureWidth` × `pictureHeight`.
    package init(width: Int, height: Int, pictureWidth: Int, pictureHeight: Int) {
        self.width = width
        self.height = height
        self.pictureWidth = pictureWidth
        self.pictureHeight = pictureHeight
    }

    /// Width over height.
    var aspect: Double {
        Double(width) / Double(max(height, 1))
    }
}

/// What a decode does to a reservation.
package enum ReservationCorrection: Sendable, Hashable {
    /// Nothing; the item keeps its height.
    case keep
    /// The item changes to this box through the anchored update.
    case resize(DisplayBox)
}

/// The bucket a display size asks for.
extension ThumbnailBucket {
    /// The spec bucket a view of `target` pixels requests: the crops for avatars (32 or 96), else the
    /// smallest scale bucket whose longer side covers the target, up to 800 × 600. Requests always use these
    /// integer buckets, never a size computed from event metadata (C93).
    package static func fitting(_ target: TargetPixels, role: MediaRole) -> ThumbnailBucket {
        switch role {
        case .avatar:
            return target.value <= 32 ? .crop32 : .crop96
        case .content, .preview:
            return [ThumbnailBucket.scale320x240, .scale640x480].first { Int($0.width) >= target.value } ?? .scale800x600
        }
    }
}
