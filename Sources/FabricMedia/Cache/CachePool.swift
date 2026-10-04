/// The disk cache's pools, each with its own budget and least-recently-used eviction (ES 1.5.3).
///
/// Separate pools keep avatars available offline whatever the user opens (MEDIA-12), and keep a 2 GB video
/// from evicting the room list's avatars. The raw values are the `pool` column of `media_entry`.
package enum CachePool: Int64, Sendable, Hashable, CaseIterable {
    /// Room list, member list and notification avatars (`crop32`, `crop96`).
    case avatars = 1
    /// Timeline thumbnails, server or sender.
    case thumbnails = 2
    /// Opened images, files, video and audio.
    case originals = 3
    /// URL preview images.
    case previews = 4

    /// The pool a resource fetched for `role` belongs in.
    package init(variant: MediaVariant, role: MediaRole) {
        switch (role, variant) {
        case (.avatar, _): self = .avatars
        case (.preview, _): self = .previews
        case (.content, .original): self = .originals
        case (.content, .serverThumbnail), (.content, .senderThumbnail): self = .thumbnails
        }
    }
}

/// Why a view shows a resource, which decides its cache pool.
package enum MediaRole: Sendable, Hashable {
    /// A room, member or notification avatar.
    case avatar
    /// Message content: a timeline image, a video poster, an opened file.
    case content
    /// The image of a URL preview.
    case preview
}

/// The byte budget of every pool (ES 1.5.3 defaults: avatars 256 MiB, thumbnails 1 GiB, originals 1 GiB,
/// previews 128 MiB). Eviction brings a pool over budget down to 80% of it.
package struct CacheBudgets: Sendable, Equatable {
    /// Bytes per pool.
    private let bytes: [CachePool: Int64]

    /// Budgets with the given byte limits; a pool without one gets its default.
    package init(_ limits: [CachePool: Int64] = [:]) {
        bytes = Dictionary(uniqueKeysWithValues: CachePool.allCases.map { ($0, limits[$0] ?? Self.defaultBytes(of: $0)) })
    }

    /// The budget of `pool`.
    package func budget(of pool: CachePool) -> Int64 {
        bytes[pool] ?? Self.defaultBytes(of: pool)
    }

    /// The size eviction brings an over-budget pool down to: 80% of its budget.
    package func evictionTarget(of pool: CachePool) -> Int64 {
        budget(of: pool) / 5 * 4
    }

    /// The default budget of `pool`.
    private static func defaultBytes(of pool: CachePool) -> Int64 {
        switch pool {
        case .avatars: 256 << 20
        case .thumbnails: 1 << 30
        case .originals: 1 << 30
        case .previews: 128 << 20
        }
    }
}

/// What a cache file holds (the `content` column).
package enum CachedContent: Int64, Sendable, Hashable {
    /// Plain bytes exactly as served.
    case plainBytes = 1
    /// Ciphertext exactly as served; plaintext of encrypted media is never cached (ES 1.5.6).
    case ciphertext = 2
}
