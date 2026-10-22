package import CoreGraphics
package import FabricAPI
package import FabricCore
package import FabricMedia

/// Which server thumbnail an avatar of a given size asks for (DESIGN.md C1, ES 1.2.6 and 1.5, CR-W14-9).
///
/// Up to 40 pt the 32 or 96 crop (32 when the drawn pixels fit in 32, else 96); from 48 pt the 320 × 240 scaled
/// thumbnail, which the avatar centre-crops to its circle (`contentsGravity = .resizeAspectFill`), because a 96 pixel
/// crop drawn at 60 or 72 pt on a 2x display is visibly soft. Avatars are downloaded without asking (MEDIA-05).
///
/// ```swift
/// let request = try AvatarImageRequest.request(for: uri, diameter: 72, backingScale: 2)
/// let subscription = await repository.subscribe(request, for: consumer)
/// ```
nonisolated package enum AvatarImageRequest {
    /// The smallest diameter, in points, that asks for the scaled thumbnail.
    package static let scaledThumbnailFrom: CGFloat = 48

    /// The thumbnail bucket for an avatar of `diameter` points drawn at `backingScale`.
    package static func bucket(diameter: CGFloat, backingScale: CGFloat) -> ThumbnailBucket {
        if diameter >= scaledThumbnailFrom {
            return .scale320x240
        }
        return diameter * backingScale <= CGFloat(ThumbnailBucket.crop32.width) ? .crop32 : .crop96
    }

    /// The media request for the avatar `uri` at `diameter` points and `backingScale`.
    package static func request(for uri: MxcUri, diameter: CGFloat, backingScale: CGFloat) throws(AvatarImageRequestError) -> MediaRequest {
        let pixels = Int(max(1, (diameter * backingScale).rounded(.up)))
        do {
            let key = try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(bucket(diameter: diameter, backingScale: backingScale), .still))
            return MediaRequest(key: key, role: .avatar, target: .image(try TargetPixels(pixels)), priority: .visible, demand: .automatic)
        } catch {
            throw .unusableSize(pixels)
        }
    }

    /// The largest centred square of an image `size` pixels across, for an avatar cut from the scaled thumbnail.
    package static func centreSquare(of size: CGSize) -> CGRect {
        let side = min(size.width, size.height)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }
}

/// Why an avatar request could not be built.
nonisolated package enum AvatarImageRequestError: Error, Sendable, Equatable {
    /// The avatar's pixel size is outside what the media repository accepts.
    case unusableSize(Int)
}
