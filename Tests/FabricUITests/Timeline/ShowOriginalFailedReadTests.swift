import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

@testable import FabricUI

/// Show Original while the timeline's own read of the store stands failed (DESIGN 3.8.6): the user's Show Original
/// reads the window again rather than going quiet; a read that brings the original selects it, and a read that fails
/// again says the rows could not be loaded, never that the message is not there. The production view over the
/// production model, its frames driven by hand; the reads fail through a switch the test turns.
@MainActor
@Suite(.scratchDirectory)
struct ShowOriginalFailedReadTests {
    /// The room.
    static let room = try! RoomId("!original:example.org")
    /// The message synced while the store's reads fail, so the window's read of it fails.
    static let late = try! EventId("$late:example.org")

    /// Three messages, the first three of the room.
    static let messages = (0..<3).map { index in
        ListsMessage("$m\(index):example.org", in: room, body: "message \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
    }

    /// Runs the frames the scene asks for, each after the reads of the model and the view's measuring are handed back,
    /// until `done` holds or nothing asks for a frame any more.
    static func settle(_ window: TimelineWindow, _ model: TimelineModel, until done: () -> Bool) async {
        while !done() {
            await model.untilQueryRunning(atMost: 1)
            await window.timeline.tasks.untilRunning(atMost: 0)
            guard window.scheduler.state == .running else {
                return
            }
            window.frames.refresh()
        }
    }

    /// Whether `model`'s last read failed.
    static func readFailed(_ model: TimelineModel) -> Bool {
        switch model.content {
        case .failed, .failedKeeping: true
        case .loading, .loaded: false
        }
    }

    /// The window's read of the message synced while reads fail failed, so the window keeps its rows without it; the
    /// store reads again. Show Original for it reads the window again and selects it, never waiting for a commit.
    @Test func showOriginalAfterAFailedReadReadsAgainAndSelectsTheOriginal() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Original", members: [ListsStore.alice])
        try await store.sync(Self.messages)
        let reader = FailingReader(store.readers)
        let window = TimelineWindow(store: store, reader: reader)
        let model = await window.show(Self.room)
        await Self.settle(window, model) { false }
        reader.failing(true)
        try await store.sync([ListsMessage(Self.late.rawValue, in: Self.room, body: "the late one", at: 1_700_000_200_000)])
        await window.run { Self.readFailed(model) }
        let keptBefore = Self.readFailed(model)
        reader.failing(false)
        var told: [OriginalUnreachable] = []
        window.timeline.onOriginalUnreachable = { _, why in told.append(why) }

        // Act
        window.timeline.showOriginal(Self.late)
        await Self.settle(window, model) { window.timeline.displayed.indices.contains(window.timeline.table.selectedRow) }
        let selected = window.timeline.displayed.indices.contains(window.timeline.table.selectedRow)
            ? window.timeline.displayed[window.timeline.table.selectedRow].id : nil
        let pending = window.timeline.pendingOriginal
        window.close()
        await store.release()

        // Assert
        #expect(keptBefore)
        #expect(selected == .item(.event(Self.late)))
        #expect(pending == nil)
        #expect(told.isEmpty)
    }

    /// The window's first read failed and every read still fails: Show Original reads once more, and when that read
    /// fails too it says the rows could not be loaded, once, and stops looking.
    @Test func showOriginalWhoseReadFailsAgainSaysTheRowsCouldNotLoad() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Original", members: [ListsStore.alice])
        try await store.sync(Self.messages)
        let reader = FailingReader(store.readers)
        reader.failing(true)
        let window = TimelineWindow(store: store, reader: reader)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        await window.run { Self.readFailed(model) }
        let failedBefore = Self.readFailed(model)
        let readsBefore = reader.reads
        var told: [OriginalUnreachable] = []
        window.timeline.onOriginalUnreachable = { _, why in told.append(why) }

        // Act
        window.timeline.showOriginal(try EventId("$m0:example.org"))
        await Self.settle(window, model) { !told.isEmpty }
        for _ in 0..<3 {
            await model.untilQueryRunning(atMost: 1)
            await window.timeline.tasks.untilRunning(atMost: 0)
            window.frames.refresh()
        }
        let pending = window.timeline.pendingOriginal
        let readsAfter = reader.reads
        window.close()
        await store.release()

        // Assert
        #expect(failedBefore)
        #expect(readsAfter > readsBefore)
        #expect(told == [.notLoaded])
        #expect(pending == nil)
    }
}

/// The store's readers behind a switch the test turns: while it is on, every read fails as a busy store's does.
final class FailingReader: SnapshotReading {
    /// The real readers.
    private let pool: ReaderPool
    /// Whether reads fail, and the reads started.
    private let state = Mutex(FailingReaderState())

    /// Reads through `pool` until the switch is turned on.
    init(_ pool: ReaderPool) {
        self.pool = pool
    }

    /// The reads started so far, failed ones included.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// Makes every read from now on fail, or read again.
    func failing(_ failing: Bool) {
        state.withLock { $0.failing = failing }
    }

    /// Fails while the switch is on; reads through the pool otherwise.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        let failing = state.withLock { state in
            state.reads += 1
            return state.failing
        }
        if failing {
            throw .busy
        }
        return try await pool.read(body)
    }
}

/// A failing reader's state.
private struct FailingReaderState {
    /// Whether reads fail.
    var failing = false
    /// Reads started.
    var reads = 0
}
