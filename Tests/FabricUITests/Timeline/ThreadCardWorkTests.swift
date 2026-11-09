import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Testing

@testable import FabricUI

/// ES-B20, the thread card's open, by the work it causes, never by time (DESIGN.md R3-8, CR-W14-12 revised; owner
/// decision 18; docs/TESTING.md rule 4): the thread's timeline is the card's `TimelineViewController` over a
/// `TimelineModel` of `.thread(root:)`, the controller and model the window's `openThread` shows in the card. Reads go
/// through a counting reader, Core Text work through the text layout's `LayoutWorkMeter`. The milliseconds of the open
/// are the release report's `app.threadOpen` (cold and warm), which fails no run.
@MainActor
@Suite(.scratchDirectory)
struct ThreadCardWorkTests {
    /// The root of the thread of `room`.
    static func root(of room: RoomId) -> String {
        "$root-\(room.rawValue.dropFirst().prefix { $0 != ":" })"
    }

    /// `count` thread replies to `root` in `room`, short and long in turn, from the account and Alice in turn.
    static func replies(_ count: Int, to root: String, in room: RoomId, from start: Int = 0) -> [ListsMessage] {
        let local = room.rawValue.dropFirst().prefix { $0 != ":" }
        let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}"#
        return (start..<(start + count)).map { index in
            let body = index % 3 == 0 ? "short \(index)" : "\(String(repeating: "a longer reply that wraps over several lines ", count: index % 3 * 2)) \(index)"
            return ListsMessage(
                "$t\(index)-\(local)", in: room, from: index % 2 == 0 ? ListsStore.me : ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"\#(body)",\#(relation)}"#, at: 1_700_000_200_000 + Int64(index) * 1_000)
        }
    }

    /// Joins `room`, places its thread root and `count` replies to it at the live end in commits of 500, and appends the
    /// replies to the thread's order as the sync merge does (`ThreadOrder.appendLive`, DC 8.5 "Live appends").
    static func seedThread(in room: RoomId, replies count: Int, store: ListsStore) async throws {
        try await store.join(room, name: "Thread", members: [ListsStore.alice])
        let root = Self.root(of: room)
        try await store.sync([ListsMessage(root, in: room, from: ListsStore.alice, body: "a thread starts here", at: 1_700_000_100_000)])
        var placed: [ListsMessage] = []
        for start in stride(from: 0, to: count, by: 500) {
            let batch = Self.replies(min(500, count - start), to: root, in: room, from: start)
            try await store.sync(batch)
            placed += batch
        }
        let rootId = try EventId(root)
        let live = try placed.map { ThreadLiveReply(event: try EventId($0.id), root: rootId) }
        let order = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive(live, batch: order, in: &txn)
        }
    }

    /// ES-B20 cold: opening a thread whose caches are empty makes the same reads before its replies show and lays out
    /// only its window, the same work for a thread of 120 replies and one of 1,200: each of the window's replies measured
    /// once off the main actor, the first screen's rows typeset once, no row measured on the main actor and no read on
    /// the main thread.
    @Test func coldThreadOpenMakesTheSameReadsAndLayoutWorkWhateverTheThreadsSize() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let small = try RoomId("!smallthread:example.org")
        let large = try RoomId("!largethread:example.org")
        try await Self.seedThread(in: small, replies: 120, store: store)
        try await Self.seedThread(in: large, replies: 1_200, store: store)

        // Act
        let smallRun = await ColdThreadOpen.open(try EventId(Self.root(of: small)), in: small, store: store)
        let largeRun = await ColdThreadOpen.open(try EventId(Self.root(of: large)), in: large, store: store)

        // Assert
        #expect(smallRun.replies == TimelineRows.page.value)
        #expect(largeRun == smallRun)
        #expect(smallRun.readsBeforeRows == 2)
        #expect(smallRun.measured == smallRun.rows)
        #expect(smallRun.prepared > 0)
        #expect(smallRun.prepared < smallRun.rows)
        #expect(smallRun.typesettings == smallRun.measured + smallRun.prepared)
        #expect(smallRun.measuredOnMainActor == 0)
        #expect(smallRun.readsOnMainThread == 0)
        await store.release()
    }

    /// ES-B20 warm: a thread shown once is warm; opened again with every read held, it shows its replies at the first
    /// refresh, from its warm window and the cached heights and lines, with no read finished and no Core Text work.
    @Test func warmThreadReopenShowsItsRepliesAtTheFirstRefreshWithNoReadAndNoLayout() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!warmthread:example.org")
        let other = try RoomId("!otherthread:example.org")
        try await Self.seedThread(in: room, replies: 40, store: store)
        try await Self.seedThread(in: other, replies: 40, store: store)
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work)
        let warm = WarmTimelines()
        var firstShown: [[TimelineRowID]] = []
        for shown in [room, other] {
            let thread = ThreadSelection.thread(root: try EventId(Self.root(of: shown)))
            let model = window.model(of: shown, thread: thread, warm: warm)
            window.timeline.show(model, history: window.pagination)
            await Self.refresh(window, model: model) {
                ThreadCardWorkTests.replies(in: window.timeline.displayed.map(\.id)) == 40 && window.scheduler.state == .paused
            }
            window.layout()
            await window.timeline.tasks.untilRunning(atMost: 0)
            firstShown.append(window.timeline.displayed.map(\.id))
        }
        let before = work.snapshot
        reader.close()

        // Act
        let thread = ThreadSelection.thread(root: try EventId(Self.root(of: room)))
        window.timeline.show(window.model(of: room, thread: thread, warm: warm), history: window.pagination)
        await window.frames.untilRunning()
        window.frames.refresh()
        let shown = window.timeline.displayed.map(\.id)
        let spent = work.snapshot.since(before)
        reader.open()

        // Assert
        #expect(Self.replies(in: shown) == 40)
        #expect(shown == firstShown[0])
        #expect(shown != firstShown[1])
        #expect(spent.count(of: .typesetting) == 0)
        #expect(spent.count(of: .rowMeasured) == 0)
        #expect(spent.count(of: .rowPrepared) == 0)
        #expect(reader.readsOnMainThread == 0)
        window.close()
        await store.release()
    }

    /// The most refreshes a thread's open runs: a cold open takes a handful (the read, its application, the measured
    /// rows), so a run that keeps asking for more is a defect the test reports instead of waiting on.
    static let refreshLimit = 100

    /// Runs `window`'s refreshes until `done` holds after one. It stops early once nothing can make `done` hold: the
    /// rows query of `model` holds no read, the timeline runs no task and the scheduler asks for no refresh, or after
    /// `refreshLimit` refreshes; so an open that never shows its replies fails at once instead of hanging.
    static func refresh(_ window: TimelineWindow, model: TimelineModel, until done: () -> Bool) async {
        var refreshes = 0
        while !done(), refreshes < refreshLimit {
            await model.untilQueryRunning(atMost: 1)
            await window.timeline.tasks.untilRunning(atMost: 0)
            guard window.scheduler.state != .paused else {
                return
            }
            window.frames.refresh()
            refreshes += 1
        }
    }

    /// The reply rows among `rows`: the event rows other than a thread's root.
    static func replies(in rows: [TimelineRowID]) -> Int {
        rows.filter { row in
            guard case .item(.event(let event)) = row else {
                return false
            }
            return !event.rawValue.hasPrefix("$root-")
        }.count
    }
}

/// What a cold thread open cost: the rows it showed, the reads it made before showing them and its layout work.
struct ColdThreadOpen: Equatable {
    /// The reply rows shown.
    let replies: Int
    /// The event rows shown: the replies and the root.
    let rows: Int
    /// Reads started before the replies were shown.
    let readsBeforeRows: Int
    /// Rows measured off the main actor.
    let measured: Int
    /// Rows typeset off the main actor.
    let prepared: Int
    /// Core Text typesettings.
    let typesettings: Int
    /// Rows measured on the main actor.
    let measuredOnMainActor: Int
    /// Reads started on the main thread.
    let readsOnMainThread: Int

    /// Opens the thread of `root` in `room` in a fresh window with empty caches and counts the work until its replies are
    /// on the table.
    @MainActor
    static func open(_ root: EventId, in room: RoomId, store: ListsStore) async -> ColdThreadOpen {
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work)
        let model = window.model(of: room, thread: .thread(root: root))
        window.timeline.show(model, history: window.pagination)
        await ThreadCardWorkTests.refresh(window, model: model) { ThreadCardWorkTests.replies(in: window.timeline.displayed.map(\.id)) > 0 }
        let ids = window.timeline.displayed.map(\.id)
        let run = ColdThreadOpen(
            replies: ThreadCardWorkTests.replies(in: ids), rows: TimelineWorkTests.messages(in: ids), readsBeforeRows: reader.reads,
            measured: work.count(of: .rowMeasured), prepared: work.count(of: .rowPrepared), typesettings: work.count(of: .typesetting),
            measuredOnMainActor: work.count(of: .rowMeasuredOnMainActor), readsOnMainThread: reader.readsOnMainThread)
        await window.timeline.tasks.untilRunning(atMost: 0)
        window.close()
        return run
    }
}
