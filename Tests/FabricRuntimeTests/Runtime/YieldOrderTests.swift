import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The order of a yield (backbone 3.3, 9.1; PN 1.3.2): the owner's background work (the intent engine, the deferred-job
/// drain, the app's bootstrap) stops together with the reconciler's loop, before the last pass, so a catch-up's
/// backlog never shares the store with the last pass and delays the handover. The homeserver never answers. The last
/// pass's 1 s bound runs on the runtime's manual clock, which nothing moves here, so the pass is never cut short and the
/// order alone decides what the chunk sees.
@Suite(.scratchDirectory)
struct YieldOrderTests {
    /// Every delivered-list read after the launch's prefix sweep is held, so the reconciler's loop waits in its first
    /// pass (the second read). The drain is in the first chunk of a data migration with one more chunk to go, held
    /// inside its transaction, when the process quits. Once the last pass reads the delivered list (the third read), the chunk
    /// is let go: its task is already cancelled, and after it commits no other chunk starts. Before, the drain stopped
    /// only after the last pass, so the chunk's task was still running when the last pass listed and the drain went on
    /// into the next chunk. The migration has only that one next chunk, so a drain that is never stopped finishes it at
    /// once and the test fails on the count instead of waiting for thousands of chunks at teardown.
    @Test
    func yieldStopsTheJobDrainBeforeTheLastPassOnManualTime() async throws {
        // Arrange
        let time = ManualTimeSource()
        let gate = ChunkGate()
        let unit = try await RuntimeUnit.make(time: time.timeSource, migrations: try DataMigrationSet([GatedMigration(gate: gate)]))
        let account = try await unit.signIn()
        try await unit.startMigration(GatedMigration.id, total: GatedMigration.items, of: account.key)
        unit.presenter.listings.hold(after: 1)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        _ = await recorder.waitForOwning()
        await gate.waitUntilHeld()
        await unit.presenter.listings.waitForReads(2)

        // Act
        let quitting = time.activity.root("test.quit") { await runtime.quit(.terminating) }
        await unit.presenter.listings.waitForReads(3)
        await gate.open()
        unit.presenter.listings.open()
        await quitting.value
        await running.value

        // Assert
        #expect(gate.firstChunk == .cancelledWhenOpened)
        #expect(gate.chunks == 1)
    }
}

/// A data migration of `items` one-item chunks, each passing `gate`, so a drain that is not stopped has a next chunk
/// after the first; it changes nothing but its cursor, and its last chunk finishes the job, so even a drain that is
/// never stopped ends at once.
private struct GatedMigration: DataMigration {
    /// `test.gated`.
    static let id = DataMigrationJobID("test.gated")
    /// Nothing a reader sees changes.
    static let readiness = DataJobReadiness.consumersCorrectMeanwhile
    /// The items, one per chunk: the held first one and one after it.
    static let items: Int64 = 2

    /// The gate every chunk passes.
    let gate: ChunkGate

    /// `items`.
    func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        Self.items
    }

    /// Passes the gate and moves the cursor one item on; the last item finishes the job.
    func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure) -> DataMigrationChunk {
        gate.pass()
        let next: Int64 =
            switch cursor.key {
            case .after(let key): key + 1
            case .beforeFirst, .notAKey: 1
            }
        guard next < Self.items else {
            return .finished(processed: 1)
        }
        return .advanced(to: MigrationCursor(after: next), processed: 1)
    }
}

/// The gate of `GatedMigration`'s chunks: it counts them and holds the first one inside its transaction until `open()`
/// (a migration chunk runs synchronously in the writer's transaction, so it blocks its thread, as `ReaderHold` does),
/// noting whether that chunk's task, the drain's, was cancelled when it was let go.
private final class ChunkGate: Sendable {
    /// The chunks so far and what the first one saw.
    private let state = Mutex(ChunkGateState())
    /// Woken when the first chunk waits and when it noted its task.
    private let changed = WakeSignal()
    /// Signalled once to let the first chunk go.
    private let release = DispatchSemaphore(value: 0)

    /// A closed gate no chunk passed.
    init() {}

    /// The chunks that started.
    var chunks: Int {
        state.withLock { $0.chunks }
    }

    /// What the first chunk saw.
    var firstChunk: FirstChunk {
        state.withLock { $0.first }
    }

    /// Counts a chunk; the first one waits until `open()` and notes whether its task was cancelled by then.
    func pass() {
        let isFirst = state.withLock { state -> Bool in
            state.chunks += 1
            guard state.chunks == 1 else {
                return false
            }
            state.first = .held
            return true
        }
        guard isFirst else {
            return
        }
        changed.notify()
        release.wait()
        let seen: FirstChunk = Task.isCancelled ? .cancelledWhenOpened : .runningWhenOpened
        state.withLock { $0.first = seen }
        changed.notify()
    }

    /// Returns once the first chunk waits at the gate.
    func waitUntilHeld() async {
        await wait { $0 != .notStarted }
    }

    /// Lets the first chunk go and returns once it noted its task.
    func open() async {
        release.signal()
        await wait { $0 == .cancelledWhenOpened || $0 == .runningWhenOpened }
    }

    /// Returns once `isReached` holds for the first chunk's state, or the calling task is cancelled.
    private func wait(until isReached: (FirstChunk) -> Bool) async {
        while true {
            let generation = changed.generation
            if isReached(firstChunk) {
                return
            }
            await changed.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }
}

/// What the first chunk of a `ChunkGate` saw.
private enum FirstChunk: Sendable, Equatable {
    /// No chunk started.
    case notStarted
    /// It waits at the gate.
    case held
    /// Its task was cancelled when the gate opened.
    case cancelledWhenOpened
    /// Its task was still running when the gate opened.
    case runningWhenOpened
}

/// The state of a `ChunkGate`.
private struct ChunkGateState {
    /// The chunks that started.
    var chunks = 0
    /// What the first one saw.
    var first = FirstChunk.notStarted
}
