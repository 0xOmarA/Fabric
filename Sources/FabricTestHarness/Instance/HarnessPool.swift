package import Foundation
internal import Synchronization

/// The process-wide cap on running servers and the allocator of per-instance run folders.
///
/// tuwunel with the test configuration uses about 36 threads, so a test process may run only
/// `FABRIC_MAX_SERVERS` instances at once (default 8); the next `acquire()` waits, in order, until an
/// instance stops and releases its slot (ES 1.13.1 `HarnessPool`). Run folders are numbered
/// `<run>/<suite>/<n>` so a failing test's server log is easy to find.
package actor HarnessPool {
    /// The pool of this process, sized by the environment.
    package static let shared = HarnessPool(environment: .current)

    /// The environment that sizes the pool and names the run folder.
    private let environment: HarnessEnvironment
    /// Slots not currently held.
    private var freeSlots: Int
    /// Callers waiting for a slot, in arrival order.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// The next folder number per suite.
    private var nextNumber: [String: Int] = [:]

    /// A pool of `environment.maximumServers` slots.
    package init(environment: HarnessEnvironment) {
        self.environment = environment
        freeSlots = environment.maximumServers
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

    /// Returns a slot, handing it to the longest waiting caller if there is one.
    fileprivate func giveBack() {
        if waiters.isEmpty {
            freeSlots += 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// Takes every slot, waiting until the running instances stop and keeping new ones from starting. Timing
    /// tests use it to measure on a quiet machine; the caller releases each slot, or hands one to
    /// `TuwunelInstance.start(_:using:)`.
    package func acquireAll() async -> [PoolSlot] {
        var slots: [PoolSlot] = []
        for _ in 0..<environment.maximumServers {
            slots.append(await acquire())
        }
        return slots
    }

    /// Slots currently held, for tests of the cap itself.
    package var heldSlots: Int {
        environment.maximumServers - freeSlots
    }

    /// Creates the next numbered folder of `suite` under the run directory.
    package func allocateDirectory(suite: String) throws(HarnessFailure) -> URL {
        let number = nextNumber[suite, default: 0]
        nextNumber[suite] = number + 1
        let directory = environment.runDirectory.appending(path: "\(suite)/\(number)", directoryHint: .isDirectory)
        return try Self.createDirectory(directory)
    }

    /// The folder of the run, created on demand.
    package func runDirectory() throws(HarnessFailure) -> URL {
        try Self.createDirectory(environment.runDirectory)
    }

    /// Creates `directory` with its parents.
    private static func createDirectory(_ directory: URL) throws(HarnessFailure) -> URL {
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
