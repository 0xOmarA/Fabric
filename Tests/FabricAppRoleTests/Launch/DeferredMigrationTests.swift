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
/// while a chunk holds the writer, and shows the job's progress in a banner that never blocks.
///
/// The scene runs on its manual clock with the in-process homeserver: the progress banner and the timeline are read
/// through their models' observed changes and the frames they ask for, never by spinning, and the held chunk is a
/// thread the test releases, so the order of every step is the test's.
@MainActor
@Suite(.scratchDirectory)
struct DeferredMigrationTests {
    /// C84: with a six-chunk data migration started as a schema step would start it, the app draws its first frame, owns
    /// the account and runs the job; while the third chunk is held inside its transaction (the writer busy), the window
    /// opens a room from the list and shows its 40 rows, the composer takes typing, and the banner shows two of six
    /// items done; once the chunk is let go the job finishes and the banner goes. No chunk ran on the main thread.
    @Test func heldMigrationChunkLeavesTheRoomTheComposerAndTheProgressBannerWorking() async throws {
        // Arrange
        let gate = MigrationGate(holdAt: 2)
        let scene = try AppScene(migrations: try DataMigrationSet([GatedMigration(total: 6, gate: gate)]), wire: .homeserver)
        let account = try await scene.signIn()
        let rooms = try (0..<3).map { SceneRoom(room: try RoomId("!migrate\($0):fabric.test"), name: "Migrate \($0)") }
        try await scene.join(rooms, in: account.key)
        try await scene.sync(
            (0..<40).map { .text("$mig\($0):fabric.test", in: rooms[1].room, body: "row \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) },
            in: account.key)
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try txn.startMigrationJob(GatedMigration.id, total: 6)
        }
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await gate.waitUntilHeld()

        // Act
        let session = try #require(composition.window?.session)
        session.open(rooms[1].room, origin: .pointer)
        await scene.settle {
            Self.messageRows(composition) >= 40 && session.banner != nil && abs(session.migrationBanner.fraction - 2.0 / 6.0) < 0.001
        }
        let rowsWhileHeld = Self.messageRows(composition)
        let bannerWhileHeld = session.migrationBanner.fraction
        let composer = try #require(composition.window?.pane.composer)
        composer.textView.insertText("typed during the migration", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = composer.textView.string
        let heldWhileInteracting = gate.isHolding
        gate.release()
        await scene.settle { session.banner == nil }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(heldWhileInteracting)
        #expect(rowsWhileHeld == 40, "\(composition.window?.timeline.displayed.map(\.id) ?? [])")
        #expect(abs(bannerWhileHeld - 2.0 / 6.0) < 0.001)
        #expect(typed == "typed during the migration")
        #expect(gate.chunks.count == 6)
        #expect(gate.chunks.allSatisfy { $0 == .offMain })
        #expect(session.banner == nil)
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
/// thread inside the transaction as a long chunk would.
final class MigrationGate: Sendable {
    /// The chunk to hold.
    private let holdAt: Int
    /// The chunks run and whether one is held.
    private let state = Mutex(GateRecord())
    /// Where the held chunk waits.
    private let condition = NSCondition()
    /// Woken when the chunk starts being held.
    private let held = WakeSignal()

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
        condition.lock()
        state.withLock { $0.holding = true }
        held.notify()
        while state.withLock({ $0.holding }) {
            condition.wait()
        }
        condition.unlock()
    }

    /// Lets the held chunk go.
    func release() {
        condition.lock()
        state.withLock { $0.holding = false }
        condition.broadcast()
        condition.unlock()
    }

    /// Returns once the chunk is held, or when the calling task is cancelled.
    func waitUntilHeld() async {
        while !isHolding, !Task.isCancelled {
            let generation = held.generation
            if isHolding {
                return
            }
            await held.wait(since: generation)
        }
    }
}

/// The chunks of a gate and its hold.
private struct GateRecord {
    /// The thread of each chunk.
    var chunks: [ChunkThread] = []
    /// Whether a chunk is held.
    var holding = false
}
