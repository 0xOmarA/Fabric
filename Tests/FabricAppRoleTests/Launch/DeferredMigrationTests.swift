import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// Deferred data migrations and the interface (DC 2.6, ES C84): data transforms run as resumable jobs after the first
/// frame, in the owner, one bounded chunk per fenced transaction; the window draws, switches rooms and takes input
/// while a chunk holds the writer, and shows the job's progress in the footer's migration line, which never blocks.
///
/// The scene runs on its manual clock with the in-process homeserver: the migration line and the timeline are read
/// through their models' observed changes and the frames they ask for, never by spinning, and the held chunk is a
/// thread the test releases, parked at a wait only the test ends, so the order of every step is the test's and a wait
/// whose condition does not hold fails when the scene comes to rest with the chunk held.
///
/// A held chunk blocks the writer's queue, and a task that awaits the writer meanwhile is neither parked nor running:
/// the scene could never come to rest while it waits. The job therefore starts only once the launch is at rest (its
/// first sync parked, its startup commits made), so while the chunk holds nothing but the test's own steps runs, and a
/// wait that does not hold fails at rest in every order the scheduler picks.
@MainActor
@Suite(.scratchDirectory)
struct DeferredMigrationTests {
    /// C84: the app draws its first frame, owns the account and comes to rest; a six-chunk data migration job then
    /// starts in one transaction of the owner's writer, as a schema step records it, and the owner's drain runs it.
    /// While the third chunk is held inside its transaction (the writer busy), the window opens a room from the list
    /// and shows its 40 rows, the composer takes typing, and the footer's line shows two of six items done; once the chunk is
    /// let go the job finishes and the line goes. No chunk ran on the main thread.
    @Test func heldMigrationChunkLeavesTheRoomTheComposerAndTheProgressBannerWorking() async throws {
        // Arrange
        let gate = MigrationGate(holdAt: 2)
        let scene = try AppScene(migrations: try DataMigrationSet([GatedMigration(total: 6, gate: gate)]), wire: .homeserver)
        scene.waitEndedOnlyByTheTest(MigrationGate.heldChunk)
        let account = try await scene.signIn()
        let rooms = try (0..<3).map { SceneRoom(room: try RoomId("!migrate\($0):fabric.test"), name: "Migrate \($0)") }
        try await scene.join(rooms, in: account.key)
        try await scene.sync(
            (0..<40).map { .text("$mig\($0):fabric.test", in: rooms[1].room, body: "row \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) },
            in: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let session = try #require(composition.window?.session)
        let rested = await scene.rest()
        let owner = session.surface.owner
        try await scene.settled(throwing: {
            try await owner.write { txn throws(StoreFailure) in
                try txn.startMigrationJob(GatedMigration.id, total: 6)
            }
        })
        await scene.settle { gate.isHolding }

        // Act
        session.open(rooms[1].room, origin: .pointer)
        let footer = try #require(composition.window?.windowHealth.footer)
        await scene.settle {
            Self.messageRows(composition) >= 40 && abs((footer.lines.last?.progress ?? -1) - 2.0 / 6.0) < 0.001
        }
        let rowsWhileHeld = Self.messageRows(composition)
        let bannerWhileHeld = footer.lines.last?.progress ?? -1
        let composer = try #require(composition.window?.pane.composer)
        composer.textView.insertText("typed during the migration", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = composer.textView.string
        let heldWhileInteracting = gate.isHolding
        gate.release()
        await scene.settle { session.migrationProgress == .none && footer.lines.allSatisfy { $0.progress == nil } }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(rested == .resting)
        #expect(heldWhileInteracting)
        #expect(rowsWhileHeld == 40, "\(composition.window?.timeline.displayed.map(\.id) ?? [])")
        #expect(abs(bannerWhileHeld - 2.0 / 6.0) < 0.001)
        #expect(typed == "typed during the migration")
        #expect(gate.chunks.count == 6)
        #expect(gate.chunks.allSatisfy { $0 == .offMain })
        #expect(footer.lines.allSatisfy { $0.progress == nil })
        #expect(end == .quit)
    }

    /// The message rows the window's timeline shows (day separators, the read marker and boundaries left out).
    static func messageRows(_ composition: AppComposition) -> Int {
        composition.window?.timeline.displayed.count { item in
            guard case .message = item.content else {
                return false
            }
            return true
        } ?? 0
    }
}

/// A data migration of `total` one-item chunks that records the thread each chunk ran on and holds one chunk inside
/// its transaction until the test lets it go.
struct GatedMigration: DataMigration {
    /// `test.gated`.
    static let id = DataMigrationJobID("test.gated")
    /// Nothing reads its items.
    static let readiness = DataJobReadiness.consumersCorrectMeanwhile

    /// The items.
    let total: Int64
    /// Records chunks and holds one.
    let gate: MigrationGate

    /// The estimate is the item count.
    func estimateTotal(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        total
    }

    /// Processes one item after the cursor, recording the thread, holding when the gate says so.
    func migrateChunk(after cursor: MigrationCursor, in txn: inout WriteTransaction) throws(StoreFailure) -> DataMigrationChunk {
        let done: Int64 =
            switch cursor.key {
            case .after(let key): key
            case .beforeFirst, .notAKey: 0
            }
        gate.chunkStarted(index: Int(done), onMain: Thread.isMainThread)
        guard done + 1 < total else {
            return .finished(processed: 1)
        }
        return .advanced(to: MigrationCursor(after: done + 1), processed: 1)
    }
}

/// Where a chunk ran.
enum ChunkThread: Sendable, Equatable {
    /// On the main thread.
    case main
    /// Anywhere else.
    case offMain
}

/// Records the chunks of a `GatedMigration` and holds the chunk at `holdAt` until `release()`, blocking the writer's
/// thread inside the transaction as a long chunk would. The task running the held chunk is parked at an external wait
/// (`heldChunk`) while it is held, so a scene that counts that wait as one only the test ends comes to rest with the
/// chunk held and fails a wait whose condition does not hold there.
final class MigrationGate: Sendable {
    /// The external wait of the task whose chunk is held.
    static let heldChunk = "test.migrationChunk"
    /// The chunk to hold.
    private let holdAt: Int
    /// The chunks run, whether one is held, and the held chunk's task.
    private let state = Mutex(GateRecord())
    /// Where the held chunk waits.
    private let condition = NSCondition()

    /// A gate holding chunk `holdAt` (0-based).
    init(holdAt: Int) {
        self.holdAt = holdAt
    }

    /// The thread of each chunk run so far.
    var chunks: [ChunkThread] {
        state.withLock { $0.chunks }
    }

    /// Whether a chunk is held now.
    var isHolding: Bool {
        state.withLock { $0.holding }
    }

    /// Records a chunk and holds it when it is the one to hold.
    func chunkStarted(index: Int, onMain: Bool) {
        state.withLock { $0.chunks.append(onMain ? .main : .offMain) }
        guard index == holdAt else {
            return
        }
        let task = ParkToken.current
        condition.lock()
        state.withLock { record in
            record.holding = true
            record.task = task
        }
        task?.park(external: Self.heldChunk)
        while state.withLock({ $0.holding }) {
            condition.wait()
        }
        condition.unlock()
    }

    /// Lets the held chunk go: its task counts busy again before its thread wakes.
    func release() {
        condition.lock()
        let task = state.withLock { record in
            record.holding = false
            defer { record.task = nil }
            return record.task
        }
        task?.unpark()
        condition.broadcast()
        condition.unlock()
    }
}

/// The chunks of a gate and its hold.
private struct GateRecord {
    /// The thread of each chunk.
    var chunks: [ChunkThread] = []
    /// Whether a chunk is held.
    var holding = false
    /// The held chunk's task, parked while it is held.
    var task: ParkToken?
}
