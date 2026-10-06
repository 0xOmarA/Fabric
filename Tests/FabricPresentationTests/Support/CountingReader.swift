import FabricPresentation
import FabricStore
import Synchronization

/// A reader pool wrapped to count its hops and, when armed, to hold a hop back until the test releases it.
///
/// Counting proves "one reader transaction per update" (PERF-07) with the real pool doing the reads; holding a
/// hop lets a test finish a newer read first and then deliver the older one, which the model must discard (Law 19).
final class CountingReader: SnapshotReading {
    /// The real readers.
    private let pool: ReaderPool
    /// Counts, the armed hold and the held hops.
    private let state = Mutex(CountingState())

    /// A counting wrapper of `pool`.
    init(_ pool: ReaderPool) {
        self.pool = pool
    }

    /// The hops started so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// Holds the next hop before it reads, until `releaseHeld()`.
    func holdNextRead() {
        state.withLock { $0.armed = true }
    }

    /// Suspends until a held hop is waiting.
    func untilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.held.isEmpty else {
                    return true
                }
                state.heldWatchers.append(continuation)
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Lets every held hop read.
    func releaseHeld() {
        let held = state.withLock { state in
            defer { state.held.removeAll() }
            return state.held
        }
        for hop in held {
            hop.resume()
        }
    }

    /// Counts the hop, waits when it is held, then reads through the pool.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        let hold = state.withLock { state -> Bool in
            state.reads += 1
            defer { state.armed = false }
            return state.armed
        }
        if hold {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let watchers = state.withLock { state in
                    state.held.append(continuation)
                    defer { state.heldWatchers.removeAll() }
                    return state.heldWatchers
                }
                for watcher in watchers {
                    watcher.resume()
                }
            }
        }
        return try await pool.read(body)
    }
}

/// The wrapper's mutable state.
private struct CountingState {
    /// Hops started.
    var reads = 0
    /// Whether the next hop is held.
    var armed = false
    /// Held hops.
    var held: [CheckedContinuation<Void, Never>] = []
    /// Tests waiting for a held hop.
    var heldWatchers: [CheckedContinuation<Void, Never>] = []
}
