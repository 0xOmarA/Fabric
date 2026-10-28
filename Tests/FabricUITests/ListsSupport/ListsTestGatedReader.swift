import FabricPresentation
import FabricStore
import Synchronization

/// The store's readers behind a gate the test closes and opens: while it is closed every read waits before it reads,
/// so a test can let a commit reach several models, run the frames that start their reads, and then let every read
/// finish before the frame that applies them, which makes the models' applications land in one frame.
final class GatedReader: SnapshotReading {
    /// The real readers.
    private let pool: ReaderPool
    /// Whether the gate is closed, and the reads waiting at it.
    private let state = Mutex(GateState())

    /// An open gate in front of `pool`.
    init(_ pool: ReaderPool) {
        self.pool = pool
    }

    /// Holds every read that starts from now on until `open()`.
    func close() {
        state.withLock { $0.closed = true }
    }

    /// Lets every held read go on, and every later one read at once.
    func open() {
        let held = state.withLock { state in
            state.closed = false
            defer { state.held.removeAll() }
            return state.held
        }
        for read in held {
            read.resume()
        }
    }

    /// Waits at a closed gate, then reads through the pool.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let closed = state.withLock { state -> Bool in
                if state.closed {
                    state.held.append(continuation)
                }
                return state.closed
            }
            if !closed {
                continuation.resume()
            }
        }
        return try await pool.read(body)
    }
}

/// A gate's state.
private struct GateState {
    /// Whether reads wait.
    var closed = false
    /// The reads waiting.
    var held: [CheckedContinuation<Void, Never>] = []
}
