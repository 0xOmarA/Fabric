internal import FabricCore
internal import Synchronization

/// Advanced Megolm ratchets kept between decryptions of one session (EI 1.20, 1.33): an optimisation,
/// never state.
///
/// Each entry is keyed by the session ID and a SHA-256 fingerprint of the held copy's first ratchet, so it
/// can only ever serve the exact copy it was computed from: a merge that replaces the copy (a lower first
/// index, EI 1.21) changes the fingerprint and misses, which is what keying by the row version achieves,
/// without the store having to pass versions in (C14). Entries hold the most recently requested ratchet;
/// a request at or after it advances from there, an earlier one starts again from the held copy. Bounded:
/// beyond `capacity` sessions the oldest entry goes.
package final class MegolmRatchetCache: Sendable {
    /// The entries behind a lock; decryption runs `@concurrent` across rooms.
    private let store: Mutex<CacheStore>
    /// The most sessions kept.
    private let capacity: Int

    /// An empty cache holding at most `capacity` sessions (at least one).
    package init(capacity: Int = 1_024) {
        self.capacity = max(1, capacity)
        store = Mutex(CacheStore())
    }

    /// The number of sessions cached.
    package var count: Int { store.withLock { $0.entries.count } }

    /// The ratchet of `session` at `index`, from the cache when it can serve, and remembered for next time.
    /// `index` must not be below the copy's first known index (checked by the caller).
    func ratchet(for session: MegolmInboundState, at index: MessageIndex) -> MegolmRatchet {
        let key = CacheKey(session: session)
        let cached = store.withLock { $0.entries[key] }
        let start = cached.flatMap { $0.index <= index ? $0 : nil } ?? session.ratchet
        let advanced = start.index == index ? start : start.advanced(to: index)
        store.withLock { $0.insert(advanced, for: key, capacity: capacity) }
        return advanced
    }
}

/// What a cache entry is keyed by.
private struct CacheKey: Hashable, Sendable {
    /// The session ID.
    let session: MegolmSessionId
    /// SHA-256 over the held copy's first index and ratchet value.
    let fingerprint: [UInt8]

    /// The key of a held copy.
    init(session: MegolmInboundState) {
        self.session = session.sessionId
        let index = (0..<4).reversed().map { UInt8(truncatingIfNeeded: session.ratchet.index.value >> ($0 * 8)) }
        fingerprint = session.ratchet.parts.withSecretBytes { SHA256Digest.hash(index + $0) }
    }
}

/// The entries and their insertion order.
private struct CacheStore {
    /// The latest ratchet per key.
    var entries: [CacheKey: MegolmRatchet] = [:]
    /// Keys oldest first, for eviction.
    var order: [CacheKey] = []

    /// Stores `ratchet` under `key`, evicting the oldest entries beyond `capacity`.
    mutating func insert(_ ratchet: MegolmRatchet, for key: CacheKey, capacity: Int) {
        if entries.updateValue(ratchet, forKey: key) == nil {
            order.append(key)
        }
        let excess = order.count - capacity
        guard excess > 0 else {
            return
        }
        order.prefix(excess).forEach { entries[$0] = nil }
        order.removeFirst(excess)
    }
}
