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
        state.withLock { $0.read(.address(uri)) }
    }

    /// Keeps `image` for `uri` unless a larger one is kept, then drops the least recently used while over the cap.
    package func keep(_ image: CGImage, for uri: MxcUri) {
        keep(image, under: .address(uri))
    }

    /// An outgoing picture has no server address yet. Its preview shares the same per-account
    /// pixel budget and purge policy as downloaded pictures.
    package func keepUpload(_ image: CGImage, for transaction: TransactionId) {
        keep(image, under: .upload(transaction))
    }

    package func uploadPreview(for transaction: TransactionId) -> CGImage? {
        state.withLock { $0.read(.upload(transaction)) }
    }

    /// Reclaim a preview when its full picture arrives or the send could not be recorded.
    package func dropUpload(for transaction: TransactionId) {
        state.withLock { state in
            if let entry = state.entries.removeValue(forKey: .upload(transaction)) {
                state.total -= entry.cost
            }
        }
    }

    private func keep(_ image: CGImage, under key: PictureKey) {
        let cost = image.bytesPerRow * image.height
        guard cost <= cap else {
            return
        }
        state.withLock { $0.keep(image, cost: cost, for: key, cap: cap) }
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

nonisolated private enum PictureKey: Hashable {
    case address(MxcUri)
    case upload(TransactionId)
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

    /// Pictures already shown or prepared for sending.
    var entries: [PictureKey: Entry] = [:]
    /// Their bytes.
    var total = 0
    /// The last use given out.
    private var clock = 0

    /// The picture under `key`, marked as just used.
    mutating func read(_ key: PictureKey) -> CGImage? {
        guard var entry = entries[key] else {
            return nil
        }
        clock += 1
        entry.used = clock
        entries[key] = entry
        return entry.image
    }

    /// Keeps `image` of `cost` under `key` unless a larger picture is kept, then trims to `cap`.
    mutating func keep(_ image: CGImage, cost: Int, for key: PictureKey, cap: Int) {
        clock += 1
        if var kept = entries[key], kept.image.width > image.width {
            kept.used = clock
            entries[key] = kept
            return
        }
        total -= entries[key]?.cost ?? 0
        entries[key] = Entry(image: image, cost: cost, used: clock)
        total += cost
        trim(to: cap)
    }

    /// Drops the least recently used pictures until at most `target` bytes are kept.
    mutating func trim(to target: Int) {
        guard total > target else {
            return
        }
        for (key, entry) in entries.sorted(by: { $0.value.used < $1.value.used }) where total > target {
            entries[key] = nil
            total -= entry.cost
        }
    }
}
