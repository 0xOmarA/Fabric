import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import Foundation
import Synchronization

/// The store's readers behind a gate the test closes and opens: while it is closed every read waits before it reads,
/// so a test can let a commit reach several models, run the frames that start their reads, and then let every read
/// finish before the frame that applies them, which makes the models' applications land in one frame. It counts the
/// reads started and those started on the main thread (`read` runs on its caller's executor, so a model whose read job
/// ran on the main actor shows here; BB 6.2). A held read parks as an external wait (`lists.gate`): the test, not the
/// window, ends it, so the window's `settle` and `show` do not wait for it.
final class GatedReader: SnapshotReading {
    /// The real readers.
    private let pool: ReaderPool
    /// Whether the gate is closed, and the reads waiting at it.
    private let state = Mutex(GateState())

    /// An open gate in front of `pool`.
    init(_ pool: ReaderPool) {
        self.pool = pool
    }

    /// The reads started so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// The reads started on the main thread so far.
    var readsOnMainThread: Int {
        state.withLock { $0.readsOnMainThread }
    }

    /// Whether the calling thread is the main thread (read in a synchronous function, where Foundation allows it).
    nonisolated static func isOnMainThread() -> Bool {
        Thread.isMainThread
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
            _ = read.resume(returning: ())
        }
    }

    /// Waits at a closed gate, then reads through the pool.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        let onMain = Self.isOnMainThread()
        await ExternalWait.wait(on: "lists.gate") { (resumer: TrackedResumer<Void, Never>) in
            let closed = state.withLock { state -> Bool in
                state.reads += 1
                state.readsOnMainThread += onMain ? 1 : 0
                if state.closed {
                    state.held.append(resumer)
                }
                return state.closed
            }
            if !closed {
                _ = resumer.resume(returning: ())
            }
        }
        return try await pool.read(body)
    }
}

/// A gate's state.
private struct GateState {
    /// Whether reads wait.
    var closed = false
    /// Reads started.
    var reads = 0
    /// Reads started on the main thread.
    var readsOnMainThread = 0
    /// The reads waiting.
    var held: [TrackedResumer<Void, Never>] = []
}

/// The store's readers with the room's rules held: every read of `RoomCapabilities` (`RoomCapabilitiesModel`'s) waits
/// until `release()`, and every other read reads at once, so a test opens a conversation whose rules are read after
/// its rows, as a busy reader pool or a slow disk makes them.
final class RulesGate: SnapshotReading {
    /// The real readers.
    private let pool: ReaderPool
    /// The reads held and the tests waiting for one.
    private let state = Mutex(RulesGateState())

    /// A gate in front of `pool` that holds the rules' reads.
    init(_ pool: ReaderPool) {
        self.pool = pool
    }

    /// The rules' reads waiting at the gate.
    var held: Int {
        state.withLock { $0.held.count }
    }

    /// Returns once a rules' read waits at the gate.
    func untilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = state.withLock { state -> Bool in
                if state.held.isEmpty {
                    state.waiters.append(continuation)
                }
                return !state.held.isEmpty
            }
            if held {
                continuation.resume()
            }
        }
    }

    /// Lets the held reads go on, and every later one read at once.
    func release() {
        let held = state.withLock { state in
            state.released = true
            defer { state.held.removeAll() }
            return state.held
        }
        for read in held {
            read.resume()
        }
    }

    /// Holds a read of the rules until `release()`, then reads through the pool.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        if Value.self == RoomCapabilities.self {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let (holding, waiters) = state.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
                    guard !state.released else {
                        return (false, [])
                    }
                    state.held.append(continuation)
                    defer { state.waiters.removeAll() }
                    return (true, state.waiters)
                }
                for waiter in waiters {
                    waiter.resume()
                }
                if !holding {
                    continuation.resume()
                }
            }
        }
        return try await pool.read(body)
    }
}

/// A rules gate's state.
private struct RulesGateState {
    /// Whether the gate let its reads go.
    var released = false
    /// The rules' reads waiting.
    var held: [CheckedContinuation<Void, Never>] = []
    /// Tests waiting for a rules' read to be held.
    var waiters: [CheckedContinuation<Void, Never>] = []
}
