package import FabricAPI
package import FabricProtocol
package import Foundation

/// What one view asks of the media repository: which resource, why, at what size, how urgently, and whether
/// the bytes may be fetched without the user asking (ES 1.5.2, 1.5.6).
///
/// ```swift
/// let request = MediaRequest(
///     key: try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.crop96, .still)),
///     role: .avatar, target: .image(try TargetPixels(96 * 2)), priority: .visible, demand: .automatic)
/// ```
package struct MediaRequest: Sendable, Hashable {
    /// The largest original video fetched to make a poster.
    package static let videoPosterByteLimit: Int64 = 25_000_000

    /// The resource.
    package let key: MediaResourceKey
    /// Why the view shows it, which picks the cache pools.
    package let role: MediaRole
    /// A decode at display size, or the file.
    package let target: MediaTarget
    /// How urgently the bytes are needed.
    package let priority: RequestPriority
    /// Whether the bytes may be downloaded automatically.
    package let demand: MediaDemand
    /// The person's automatic download limit as it is now, when the demand's limit follows it: the repository allows the
    /// lower of the two (`demandNow`).
    package let limitNow: DownloadLimitNow?

    /// A request.
    package init(
        key: MediaResourceKey, role: MediaRole, target: MediaTarget, priority: RequestPriority, demand: MediaDemand, limitNow: DownloadLimitNow? = nil
    ) {
        self.key = key
        self.role = role
        self.target = target
        self.priority = priority
        self.demand = demand
        self.limitNow = limitNow
    }

    /// This request with a demand up to a limit following `limit` as the person sets it; any other demand is left as
    /// it is.
    package func following(_ limit: DownloadLimitNow) -> MediaRequest {
        guard case .automaticUpTo = demand else {
            return self
        }
        return MediaRequest(key: key, role: role, target: target, priority: priority, demand: demand, limitNow: limit)
    }

    /// The demand as it stands now: up to the lower of its own limit and the person's limit of this moment.
    package var demandNow: MediaDemand {
        guard let limitNow, case .automaticUpTo(let limit, let declared) = demand, let now = try? ByteCount(max(limitNow.bytes, 0)) else {
            return demand
        }
        return .automaticUpTo(min(limit, now), declared: declared)
    }
}

/// What a view does with a resource.
package enum MediaTarget: Sendable, Hashable {
    /// Shows it as an image whose longer side is at most this many pixels.
    case image(TargetPixels)
    /// A still frame from a small video, at the tile's display size.
    case videoPoster(TargetPixels)
    /// Uses the file (video, audio, a file row, Quick Look, saving).
    case file
}

/// The longer side, in pixels, an image is decoded to: the view's size in points times its backing scale.
///
/// Positive and at most 16,384 by construction, so a decode can never be asked for zero pixels or for the
/// full resolution of a 200-megapixel image by accident.
package struct TargetPixels: Sendable, Hashable, Comparable {
    /// The accepted range.
    package static let range = 1...16_384

    /// The longer side in pixels.
    package let value: Int

    /// A size in `range`.
    package init(_ value: Int) throws(MediaRequestError) {
        guard Self.range.contains(value) else {
            throw .targetOutOfRange(value)
        }
        self.value = value
    }

    /// Orders by size.
    package static func < (lhs: TargetPixels, rhs: TargetPixels) -> Bool { lhs.value < rhs.value }
}

/// Whether bytes may be downloaded without the user asking (MEDIA-05).
package enum MediaDemand: Sendable, Hashable {
    /// Always: avatars, thumbnails, plain images.
    case automatic
    /// Only when the declared size is valid and at most `limit` (encrypted images, ES 1.5.6: 1 MiB by
    /// default); otherwise the resource waits for the user.
    case automaticUpTo(ByteCount, declared: DeclaredByteCount)
    /// Only on user action: videos and files.
    case userAction(declared: DeclaredByteCount)
}

/// The view a subscription belongs to; interest is counted per consumer (ES 1.5.2).
package struct MediaConsumer: Sendable, Hashable {
    /// A random identity.
    let id: UUID

    /// A new consumer.
    package init() {
        id = UUID()
    }
}

/// Why a media request could not be built.
package enum MediaRequestError: Error, Sendable, Equatable {
    /// The pixel size is outside `TargetPixels.range`.
    case targetOutOfRange(Int)
}
