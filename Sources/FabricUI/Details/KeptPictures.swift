package import AppKit
package import FabricCore
package import FabricMedia
internal import Synchronization

/// The people's pictures an account's window has shown, so a view that shows the same person again draws their picture
/// in its first frame (R15; DESIGN.md C28): the conversation's avatar sources keep each picture they hand out here, and
/// the profile card, the profile panel and the room preview draw the kept one at once, then the sharper size when it
/// arrives.
///
/// The timeline's media rows keep their pictures in a second one (`RepositoryMediaInterest`), so a conversation shown
/// again draws its pictures in its first frame instead of their placeholders.
///
/// One picture per address, the largest decoded so far, costed by the bytes of its pixels (`bytesPerRow × height`) and
/// held under `cap`, by default `byteCap`, the repository's own avatar cap: the least recently kept or read go first,
/// and a picture larger than the whole cap is not kept. It follows the purges of the repository's decoded-image cache (`DecodedPurges`): a
/// memory warning or a critical event empties it, the app hidden halves it. It lives with the account's window session
/// and goes with it.
///
/// ```swift
/// let kept = KeptPictures(following: repository.decodedPurges)
/// let avatars = RepositoryRoomAvatars(repository: repository, kept: kept)
/// if let image = kept.picture(of: uri) { card.show(photo: image) }
/// ```
nonisolated package final class KeptPictures: DecodedPurgeListener {
    /// The most bytes kept by default: the repository's avatar pool (`DecodedCacheCaps.standard`), 32 MiB.
    package static let byteCap = 32 << 20
    /// The most bytes kept by the timeline's pictures: 64 MiB, a quarter of the repository's largest content pool.
    package static let timelineCap = 64 << 20

    /// The most bytes this one keeps.
    package let cap: Int

    /// The pictures and their order of use.
    private let state = Mutex(KeptState())

    /// Nothing kept, at most `cap` bytes, following `purges` when given (the account's repository's).
    package init(following purges: DecodedPurges? = nil, cap: Int = KeptPictures.byteCap) {
        self.cap = cap
        purges?.follow(self)
    }

    /// The picture kept for `uri`, the largest shown so far, marked as just used.
    package func picture(of uri: MxcUri) -> CGImage? {
        state.withLock { $0.read(uri) }
    }

    /// Keeps `image` for `uri` unless a larger one is kept, then drops the least recently used while over the cap.
    package func keep(_ image: CGImage, for uri: MxcUri) {
        let cost = image.bytesPerRow * image.height
        guard cost <= cap else {
            return
        }
        state.withLock { $0.keep(image, cost: cost, for: uri, cap: cap) }
    }

    /// How many addresses are kept (tests).
    package var count: Int {
        state.withLock { $0.entries.count }
    }

    /// The bytes kept (tests).
    package var bytes: Int {
        state.withLock { $0.total }
    }

    /// The repository's decoded cache purged: a warning or a critical event empties what is kept, the app hidden halves it.
    package func decodedImagesPurged(_ pressure: MemoryPressure) {
        let target: Int =
            switch pressure {
            case .warning, .critical: 0
            case .appHidden: cap / 2
            }
        state.withLock { $0.trim(to: target) }
    }
}

/// The kept pictures, each with its cost and when it was last used.
nonisolated private struct KeptState {
    /// One kept picture.
    nonisolated struct Entry {
        /// The picture.
        let image: CGImage
        /// Its bytes.
        let cost: Int
        /// When it was last kept or read (a counter).
        var used: Int
    }

    /// The pictures by address.
    var entries: [MxcUri: Entry] = [:]
    /// Their bytes.
    var total = 0
    /// The last use given out.
    private var clock = 0

    /// The picture of `uri`, marked as just used.
    mutating func read(_ uri: MxcUri) -> CGImage? {
        guard var entry = entries[uri] else {
            return nil
        }
        clock += 1
        entry.used = clock
        entries[uri] = entry
        return entry.image
    }

    /// Keeps `image` of `cost` for `uri` unless a larger picture is kept, then trims to `cap`.
    mutating func keep(_ image: CGImage, cost: Int, for uri: MxcUri, cap: Int) {
        clock += 1
        if var kept = entries[uri], kept.image.width > image.width {
            kept.used = clock
            entries[uri] = kept
            return
        }
        total -= entries[uri]?.cost ?? 0
        entries[uri] = Entry(image: image, cost: cost, used: clock)
        total += cost
        trim(to: cap)
    }

    /// Drops the least recently used pictures until at most `target` bytes are kept.
    mutating func trim(to target: Int) {
        guard total > target else {
            return
        }
        for (uri, entry) in entries.sorted(by: { $0.value.used < $1.value.used }) where total > target {
            entries[uri] = nil
            total -= entry.cost
        }
    }
}
