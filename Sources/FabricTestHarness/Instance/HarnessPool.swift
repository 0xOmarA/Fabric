package import Foundation
internal import Synchronization

/// The process-wide cap on running servers and the allocator of per-instance run folders.
///
/// tuwunel with the test configuration uses about 36 threads, so a test process may run only
/// `FABRIC_MAX_SERVERS` instances at once (default 8); the next `acquire()` waits, in order, until an
/// instance stops and releases its slot (ES 1.13.1 `HarnessPool`). A test with a time limit takes its slots
/// before the limit starts, with `reserve(_:)`, so the wait for other tests' servers is never counted against
/// it (see `SlotReservation`).
///
/// A caller that needs several slots (`acquireAll`, a reservation of more than one) takes them together once
/// that many are free and holds none while it waits, and a free slot goes to the first waiting caller whose
/// whole request fits. So a test that holds one slot and asks for a second (two servers at once) is never stuck
/// behind a caller that waits for its slot; the larger request waits instead until enough slots are free at
/// once.
///
/// Run folders are numbered `<run>/<suite>/<n>` so a failing test's server log is easy to find.
package actor HarnessPool {
    /// The pool of this process, sized by the environment.
    package static let shared = HarnessPool(environment: .current)

    /// The environment that sizes the pool and names the run folder.
    private let environment: HarnessEnvironment
    /// Slots not currently held.
    private var freeSlots: Int
    /// Callers waiting for slots, in arrival order.
    private var waiters: [SlotRequest] = []
    /// The next folder number per suite.
    private var nextNumber: [String: Int] = [:]

    /// A pool of `environment.maximumServers` slots.
    package init(environment: HarnessEnvironment) {
        self.environment = environment
        freeSlots = environment.maximumServers
    }

    /// Takes a slot, waiting while all are held. The slot must be released exactly once, by `release`.
    package func acquire() async -> PoolSlot {
        await take(1)
        return PoolSlot(pool: self)
    }

    /// Takes every slot at once, waiting until no instance runs; while the caller holds them no instance starts.
    /// Timing tests use it to measure on a quiet machine; the caller releases each slot, or hands one to
    /// `TuwunelInstance.start(_:using:)`.
    package func acquireAll() async -> [PoolSlot] {
        await take(environment.maximumServers)
        return mint(environment.maximumServers)
    }

    /// Runs `body` while this caller holds every slot, so no other test starts a server meanwhile, and returns
    /// every slot to the pool when `body` ends, whether it returned or threw.
    ///
    /// Timing tests measure on a quiet machine this way: `body` gets one of the slots to hand to
    /// `TuwunelInstance.start(_:using:)` or `withInstance(_:using:body:)`; the others stay held until `body` ends.
    /// Taking the slots with `acquireAll` and returning them only after a successful measurement left them held
    /// when the start or a request threw, and every later test of the run then waited for slots forever.
    ///
    /// ```swift
    /// let status = try await HarnessPool.shared.withEverySlot { slot in
    ///     try await TuwunelInstance.withInstance(InstanceVariant(), using: slot) { instance in ... }
    /// }
    /// ```
    nonisolated package func withEverySlot<Value: Sendable, Failure: Error>(
        _ body: @Sendable (PoolSlot) async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        let every = await takeEverySlot()
        let outcome: Result<Value, Failure>
        do throws(Failure) {
            outcome = .success(try await body(every.lent))
        } catch {
            outcome = .failure(error)
        }
        for slot in [every.lent] + every.held {
            await slot.release()
        }
        return try outcome.get()
    }

    /// Takes `count` slots together for a test's `SlotReservation`, waiting until that many are free.
    ///
    /// The slots are taken at once rather than one by one, so a reservation never holds part of what it needs
    /// while it waits for the rest. A count below one or above the pool's size could never be granted and is
    /// refused at once.
    package func reserve(_ count: Int) async throws(HarnessFailure) -> SlotReservation {
        guard (1...environment.maximumServers).contains(count) else {
            throw .reservationRefused(requested: count, poolSize: environment.maximumServers)
        }
        await take(count)
        return SlotReservation(slots: mint(count))
    }

    /// Slots currently held, for tests of the cap itself.
    package var heldSlots: Int {
        environment.maximumServers - freeSlots
    }

    /// Callers waiting for slots, for tests of the cap itself.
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

    /// Returns a slot and hands the free slots, in arrival order, to every waiting caller whose whole request
    /// fits.
    fileprivate func giveBack() {
        freeSlots += 1
        while let index = waiters.firstIndex(where: { $0.count <= freeSlots }) {
            let granted = waiters.remove(at: index)
            freeSlots -= granted.count
            granted.continuation.resume()
        }
    }

    /// Waits until `count` slots are free, then takes them together.
    ///
    /// A caller whose request fits takes the free slots even while a larger request waits for more: holding
    /// them back for it would leave a test that holds one slot and asks for a second waiting for a caller that
    /// waits for that test's slot.
    private func take(_ count: Int) async {
        guard freeSlots >= count else {
            await withCheckedContinuation { waiters.append(SlotRequest(count: count, continuation: $0)) }
            return
        }
        freeSlots -= count
    }

    /// Waits until no slot is held and takes them all: one to lend to the caller's instance, the rest held.
    private func takeEverySlot() async -> EverySlot {
        await take(environment.maximumServers)
        return EverySlot(lent: PoolSlot(pool: self), held: mint(environment.maximumServers - 1))
    }

    /// `count` handles of slots this pool just counted as held.
    private func mint(_ count: Int) -> [PoolSlot] {
        (0..<count).map { _ in PoolSlot(pool: self) }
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

/// Every slot of the pool, taken by `withEverySlot`.
private struct EverySlot: Sendable {
    /// The slot the caller's instance runs on.
    let lent: PoolSlot
    /// The other slots, held so no other server starts.
    let held: [PoolSlot]
}

/// A caller of `HarnessPool` waiting for slots.
private struct SlotRequest {
    /// How many slots it takes together.
    let count: Int
    /// Resumed once the slots are counted as its own.
    let continuation: CheckedContinuation<Void, Never>
}
