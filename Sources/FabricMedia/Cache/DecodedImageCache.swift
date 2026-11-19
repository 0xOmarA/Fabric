package import FabricCore
internal import Foundation

/// Decoded images in memory, costed by the bytes their pixels occupy (ES 1.5.3).
///
/// Two pools: content (timeline images, previews) capped at `min(256 MiB, physical memory / 32)` and avatars
/// capped at 32 MiB, so scrolling a gallery never pushes the room list's avatars out. Each pool evicts least
/// recently used entries when an insert passes its cap. Memory pressure purges: to 25% on a warning, to
/// nothing on a critical event, to 50% when the app is hidden. Only display-size decodes live here; nothing
/// caches a full-resolution decode for the timeline (MEM-11).
///
/// ```swift
/// if let hit = await decoded.image(for: entry) { return .ready(hit) }
/// await decoded.insert(image, for: entry)
/// ```
package actor DecodedImageCache {
    /// The caps.
    private let caps: DecodedCacheCaps
    /// The entries of each pool, in least-recently-used order (first is oldest). Every change goes through
    /// `changePools`, which keeps the census equal to what the pools hold.
    private var pools: [DecodedPool: PoolEntries] = [.content: PoolEntries(), .avatars: PoolEntries()]
    /// The decodes held (`cache.decodedImages.entries`, backbone 6.4).
    private let entries: LiveCounter
    /// Their bytes in memory (`cache.decodedImages.bytes`, backbone 6.4): never above the two caps.
    private let bytes: HeldBytes
    /// The memory layers that purge with this cache (the window's kept pictures, R15).
    package nonisolated let purges = DecodedPurges()

    /// A cache with the given caps (the defaults of ES 1.5.3 unless a test sets smaller ones), counting in `census`.
    package init(caps: DecodedCacheCaps = .standard, census: ResourceCensus = .standalone()) {
        self.caps = caps
        entries = census.counter(CensusName("cache.decodedImages.entries"))
        bytes = census.heldBytes(CensusName("cache.decodedImages.bytes"))
    }

    /// The cache is gone with every decode it held.
    deinit {
        let held = PoolHolding(pools)
        entries.moved(from: held.entries, to: 0)
        bytes.release(held.bytes)
    }

    /// The decode stored for `entry`, marked as just used.
    package func image(for entry: DecodedEntry) -> DecodedMediaRef? {
        pools[entry.pool]?.touch(entry)
    }

    /// Stores a decode, evicting least recently used entries of its pool while the pool is over its cap.
    /// A decode larger than the whole cap is not stored.
    package func insert(_ decoded: DecodedMediaRef, cost: Int, for entry: DecodedEntry) {
        let cap = caps.cap(of: entry.pool)
        guard cost <= cap, var pool = pools[entry.pool] else {
            return
        }
        pool.store(decoded, cost: cost, for: entry)
        pool.trim(to: cap)
        changePools { $0[entry.pool] = pool }
    }

    /// Drops every decode of a resource (a redaction, a corrupted cache file).
    package func remove(_ key: MediaResourceKey) {
        changePools { pools in
            for pool in DecodedPool.allCases {
                pools[pool]?.removeAll { $0.key == key }
            }
        }
    }

    /// Purges both pools to the level `pressure` asks for.
    package func purge(_ pressure: MemoryPressure) {
        for pool in DecodedPool.allCases {
            let cap = caps.cap(of: pool)
            let target: Int =
                switch pressure {
                case .warning: cap / 4
                case .critical: 0
                case .appHidden: cap / 2
                }
            changePools { $0[pool]?.trim(to: target) }
        }
        purges.send(pressure)
    }

    /// Applies `change` to the pools and moves the census with what they hold.
    private func changePools(_ change: (inout [DecodedPool: PoolEntries]) -> Void) {
        let before = PoolHolding(pools)
        change(&pools)
        let after = PoolHolding(pools)
        entries.moved(from: before.entries, to: after.entries)
        if after.bytes > before.bytes {
            bytes.hold(after.bytes &- before.bytes)
        } else if after.bytes < before.bytes {
            bytes.release(before.bytes &- after.bytes)
        }
    }

    /// The bytes held in `pool`.
    package func cost(of pool: DecodedPool) -> Int {
        pools[pool]?.total ?? 0
    }
}

/// The identity of one decode: a resource at one display size, in the pool its role belongs to.
package struct DecodedEntry: Sendable, Hashable {
    /// The resource.
    package let key: MediaResourceKey
    /// The size it was decoded at.
    package let target: TargetPixels
    /// Whether these pixels were extracted from a video track.
    private let videoPoster: Bool
    /// The pool.
    package let pool: DecodedPool

    /// The decode of `key` at `target` for a view with `role`.
    package init(key: MediaResourceKey, target: TargetPixels, role: MediaRole, videoPoster: Bool = false) {
        self.key = key
        self.target = target
        self.videoPoster = videoPoster
        pool =
            switch role {
            case .avatar: .avatars
            case .content, .preview: .content
            }
    }
}

/// The two memory pools of decoded images.
package enum DecodedPool: Sendable, Hashable, CaseIterable {
    /// Timeline images, galleries, previews.
    case content
    /// Avatars of the room list, member list and notifications.
    case avatars
}

/// The byte caps of the two pools.
package struct DecodedCacheCaps: Sendable, Equatable {
    /// The content pool's cap.
    package let content: Int
    /// The avatar pool's cap.
    package let avatars: Int

    /// Caps in bytes.
    package init(content: Int, avatars: Int) {
        self.content = content
        self.avatars = avatars
    }

    /// The caps of ES 1.5.3 on this Mac: content `min(256 MiB, physical memory / 32)`, avatars 32 MiB.
    package static var standard: DecodedCacheCaps {
        let physical = Int(clamping: ProcessInfo.processInfo.physicalMemory)
        return DecodedCacheCaps(content: min(256 << 20, physical / 32), avatars: 32 << 20)
    }

    /// The cap of `pool`.
    func cap(of pool: DecodedPool) -> Int {
        switch pool {
        case .content: content
        case .avatars: avatars
        }
    }
}

/// Why decoded images are purged.
package enum MemoryPressure: Sendable, Hashable {
    /// The system's memory-pressure warning: keep a quarter.
    case warning
    /// The system's critical memory pressure: keep nothing.
    case critical
    /// The app was hidden: keep half.
    case appHidden
}

/// What the pools hold, as the census counts it.
private struct PoolHolding {
    /// The decodes.
    let entries: Int
    /// Their bytes.
    let bytes: Int

    /// What `pools` hold together.
    init(_ pools: [DecodedPool: PoolEntries]) {
        entries = pools.values.reduce(0) { $0 &+ $1.count }
        bytes = pools.values.reduce(0) { $0 &+ $1.total }
    }
}

/// The entries of one pool in least-recently-used order.
///
/// Every use stamps the entry with the next number and appends a record of the stamp; an entry's current record is
/// the one whose stamp it still carries, and the others are stale. The oldest entry is the first current record from
/// the front, and the records are compacted once stale ones outnumber the entries, so a touch costs O(1) amortised and
/// trimming k entries costs O(k) amortised, however many decodes the pool holds (an avatar pool holds thousands).
private struct PoolEntries {
    /// One use of an entry.
    private struct Record {
        /// The entry used.
        let entry: DecodedEntry
        /// The stamp of that use.
        let stamp: UInt64
    }

    /// The records, oldest first from `head`.
    private var order: [Record] = []
    /// The first record not yet passed over.
    private var head = 0
    /// The decodes and their costs, each with the stamp of its latest use.
    private var stored: [DecodedEntry: StoredDecode] = [:]
    /// The stamp of the latest use.
    private var lastStamp: UInt64 = 0
    /// The sum of the costs.
    private(set) var total = 0

    /// The number of decodes.
    var count: Int { stored.count }

    /// The decode of `entry`, moved to the most recently used end.
    mutating func touch(_ entry: DecodedEntry) -> DecodedMediaRef? {
        guard var decode = stored[entry] else {
            return nil
        }
        decode.stamp = use(entry)
        stored[entry] = decode
        return decode.decoded
    }

    /// Stores (or replaces) the decode of `entry` as the most recently used.
    mutating func store(_ decoded: DecodedMediaRef, cost: Int, for entry: DecodedEntry) {
        remove(entry)
        stored[entry] = StoredDecode(decoded: decoded, cost: cost, stamp: use(entry))
        total += cost
    }

    /// Removes the oldest entries until the total is at most `target` bytes.
    mutating func trim(to target: Int) {
        while total > target, let oldest = oldest() {
            remove(oldest)
        }
    }

    /// Removes every entry matching `predicate`.
    mutating func removeAll(where predicate: (DecodedEntry) -> Bool) {
        stored.keys.filter(predicate).forEach { remove($0) }
    }

    /// Removes one entry; its records become stale.
    private mutating func remove(_ entry: DecodedEntry) {
        guard let decode = stored.removeValue(forKey: entry) else {
            return
        }
        total -= decode.cost
    }

    /// Records a use of `entry` and returns its stamp.
    private mutating func use(_ entry: DecodedEntry) -> UInt64 {
        lastStamp += 1
        order.append(Record(entry: entry, stamp: lastStamp))
        if order.count - head > 2 * stored.count + 16 {
            order = order[head...].filter { stored[$0.entry]?.stamp == $0.stamp || $0.entry == entry && $0.stamp == lastStamp }
            head = 0
        }
        return lastStamp
    }

    /// The least recently used entry, passing over stale records; nil when the pool is empty.
    private mutating func oldest() -> DecodedEntry? {
        while head < order.count {
            let record = order[head]
            if stored[record.entry]?.stamp == record.stamp {
                return record.entry
            }
            head += 1
        }
        return nil
    }
}

/// One stored decode.
private struct StoredDecode {
    /// The decode.
    let decoded: DecodedMediaRef
    /// Its bytes in memory.
    let cost: Int
    /// The stamp of its latest use.
    var stamp: UInt64
}
