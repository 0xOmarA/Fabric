import FabricPresentation
import FabricStore
import Foundation
import Synchronization

/// A reader pool wrapped to count its hops and, when armed, to hold a hop back until the test releases it, or to fail
/// every hop while its failing switch is on.
///
/// Counting proves "one reader transaction per update" (PERF-07) with the real pool doing the reads; holding a
/// hop lets a test finish a newer read first and then deliver the older one, which the model must discard (Law 19).
/// It also counts the hops started on the main thread: `read` runs on its caller's executor
/// (`NonisolatedNonsendingByDefault`), so a model whose read job ran on the main actor would show here (BB 6.2: the main
/// thread only draws).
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

    /// Reader hops that verified the snapshot without stepping a SQL statement.
    var versionChecks: Int {
        state.withLock { $0.versionChecks }
    }

    /// The hops started on the main thread so far.
    var readsOnMainThread: Int {
        state.withLock { $0.readsOnMainThread }
    }

    /// Whether the calling thread is the main thread (read in a synchronous function, where Foundation allows it).
    nonisolated static func isOnMainThread() -> Bool {
        Thread.isMainThread
    }

    /// Makes every hop from now on fail as a busy store does, or read again.
    func failing(_ failing: Bool) {
        state.withLock { $0.failing = failing }
    }

    /// Holds the next hop before it reads, until `releaseHeld()`.
    func holdNextRead() {
        state.withLock { $0.armed = true }
    }

    /// Lets the next hop read, then holds its result back until `releaseHeld()`: a read that saw the store as it was
    /// before a commit the test makes while it is held.
    func holdNextResult() {
        state.withLock { $0.armedAfterReading = true }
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
        let onMain = Self.isOnMainThread()
        let (hold, holdResult, failing) = state.withLock { state -> (Bool, Bool, Bool) in
            state.reads += 1
            state.readsOnMainThread += onMain ? 1 : 0
            defer {
                state.armed = false
                state.armedAfterReading = false
            }
            return (state.armed, state.armedAfterReading, state.failing)
        }
        if failing {
            throw .busy
        }
        if hold {
            await waitForRelease()
        }
        let result = try await pool.read { snapshot throws(StoreFailure) in
            let start = snapshot.statementSteps
            let value = try body(snapshot)
            if snapshot.statementSteps == start {
                self.state.withLock { $0.versionChecks += 1 }
            }
            return value
        }
        if holdResult {
            await waitForRelease()
        }
        return result
    }

    /// Parks the hop among the held ones until `releaseHeld()`, waking the tests waiting for a held hop.
    private func waitForRelease() async {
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
}

/// The wrapper's mutable state.
private struct CountingState {
    /// Hops started.
    var reads = 0
    /// Hops that ran no statements.
    var versionChecks = 0
    /// Hops started on the main thread.
    var readsOnMainThread = 0
    /// Whether the next hop is held.
    var armed = false
    /// Whether the next hop's result is held once it has read.
    var armedAfterReading = false
    /// Whether every hop fails.
    var failing = false
    /// Held hops.
    var held: [CheckedContinuation<Void, Never>] = []
    /// Tests waiting for a held hop.
    var heldWatchers: [CheckedContinuation<Void, Never>] = []
}
