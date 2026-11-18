internal import Synchronization

/// Who hears the decoded-image cache purge (ES 1.5.3): a memory layer that holds decoded pictures outside the cache (the
/// window's kept pictures, R15) follows the same purges, so a memory warning frees what it holds too. Listeners are held
/// weakly; one that went is dropped at the next purge.
///
/// ```swift
/// decoded.purges.follow(kept)
/// await decoded.purge(.warning)   // kept.decodedImagesPurged(.warning) runs
/// ```
package final class DecodedPurges: Sendable {
    /// The listeners, weakly.
    private let listeners = Mutex<[WeakPurgeListener]>([])

    /// Nobody listens.
    package init() {}

    /// Adds `listener` until it goes.
    package func follow(_ listener: some DecodedPurgeListener) {
        listeners.withLock { $0.append(WeakPurgeListener(listener: listener)) }
    }

    /// Tells every listener still alive of `pressure`.
    func send(_ pressure: MemoryPressure) {
        let alive = listeners.withLock { listeners in
            listeners.removeAll { $0.listener == nil }
            return listeners.compactMap(\.listener)
        }
        for listener in alive {
            listener.decodedImagesPurged(pressure)
        }
    }
}

/// A memory layer that purges with the decoded-image cache.
package protocol DecodedPurgeListener: AnyObject, Sendable {
    /// The cache purged to the level `pressure` asks for; called on the cache's executor.
    func decodedImagesPurged(_ pressure: MemoryPressure)
}

/// One listener, weakly.
private struct WeakPurgeListener: Sendable {
    /// The listener while it lives.
    weak var listener: (any DecodedPurgeListener)?
}
