package import Foundation
internal import Synchronization

/// The process-wide cap on running exclusive servers and the allocator of per-instance run folders.
///
/// A test that only needs tuwunel to answer gets a tenant of a shared server (`ServerFarm`), which takes no slot. The
/// few tests that own a server process (`TuwunelInstance.start`: harness self-tests, and tests that stop, damage or
/// reconfigure a server) take one of `HarnessPool.exclusiveCapacity` slots: tuwunel with the test configuration uses
/// about 36 threads, so a test process runs only that many exclusive servers at once, and the next `acquire()` waits,
/// in arrival order, until one stops and releases its slot (ES 1.13.1). The cap is a constant of the harness, not a
/// variable of the runner: no test reserves slots ahead of its time limit any more (CR-W13-86), so nothing outside the
/// pool needs to know its size.
///
/// Run folders are numbered `<run>/<suite>/<n>` so a failing test's server log is easy to find.
package actor HarnessPool {
    /// The pool of this process.
    package static let shared = HarnessPool(environment: .current)

    /// How many exclusive servers a test process runs at once: four, the cap `scripts/test.sh` set on this machine's
    /// sixteen cores before the shared servers took the load off the pool.
    package static let exclusiveCapacity = 4

    /// The environment that names the run folder.
    private let environment: HarnessEnvironment
    /// How many slots the pool has.
    private let capacity: Int
    /// Slots not currently held.
    private var freeSlots: Int
    /// Callers waiting for a slot, in arrival order.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// The next folder number per suite.
    private var nextNumber: [String: Int] = [:]

    /// A pool of `capacity` slots (at least one, so every `acquire()` can be granted) whose run folders live in
    /// `environment`'s run folder; the harness's self-tests build small pools of their own.
    package init(capacity: Int = HarnessPool.exclusiveCapacity, environment: HarnessEnvironment) {
        self.environment = environment
        self.capacity = max(1, capacity)
        freeSlots = max(1, capacity)
    }

    /// Takes a slot, waiting while all are held. The slot must be released exactly once, by `release`.
    package func acquire() async -> PoolSlot {
        if freeSlots > 0 {
            freeSlots -= 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
        return PoolSlot(pool: self)
    }

    /// Slots currently held, for tests of the cap itself.
    package var heldSlots: Int {
        capacity - freeSlots
    }

    /// Callers waiting for a slot, for tests of the cap itself.
    package var waitingCallers: Int {
        waiters.count
    }

    /// Creates the next numbered folder of `suite` under the run directory, one no other process has.
    ///
    /// Processes share a run folder (an exit-test child runs in its parent's), and each counts from 0, so a number
    /// another process created already is skipped: the folder is created exclusively, and an existing one means the
    /// next number. A folder left by a killed child is never reused, so a template is never cloned onto its database.
    package func allocateDirectory(suite: String) throws(HarnessFailure) -> URL {
        let parent = try Self.createDirectory(try environment.runDirectory().appending(path: suite, directoryHint: .isDirectory))
        while true {
            let number = nextNumber[suite, default: 0]
            nextNumber[suite] = number + 1
            let directory = parent.appending(path: "\(number)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                return directory
            } catch CocoaError.fileWriteFileExists {
                continue
            } catch {
                /* FileManager throws Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "create folder", path: directory.path(), reason: "\(error)")
            }
        }
    }

    /// The folder of the run, created on demand.
    package func runDirectory() throws(HarnessFailure) -> URL {
        try Self.createDirectory(environment.runDirectory())
    }

    /// Returns a slot: to the first waiting caller, or to the free slots when nobody waits.
    fileprivate func giveBack() {
        guard waiters.isEmpty else {
            waiters.removeFirst().resume()
            return
        }
        freeSlots += 1
    }

    /// Creates `directory` with its parents.
    static func createDirectory(_ directory: URL) throws(HarnessFailure) -> URL {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create folder", path: directory.path(), reason: "\(error)")
        }
        return directory
    }
}

/// One held slot of the `HarnessPool`.
package final class PoolSlot: Sendable {
    /// The pool the slot goes back to.
    private let pool: HarnessPool
    /// Whether the slot is still held.
    private let state = Mutex<SlotState>(.held)

    /// A slot of `pool`.
    fileprivate init(pool: HarnessPool) {
        self.pool = pool
    }

    /// Returns the slot; a second call does nothing.
    package func release() async {
        let previous = state.withLock { state in
            defer { state = .returned }
            return state
        }
        if previous == .held {
            await pool.giveBack()
        }
    }
}

/// Whether a `PoolSlot` still counts against the cap.
private enum SlotState: Sendable, Equatable {
    /// The slot is in use.
    case held
    /// The slot went back to the pool.
    case returned
}
