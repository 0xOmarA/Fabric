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
/// decision 18; docs/TESTING.md rule 4). The thread is opened as the window's `openThread` opens it: the card
/// (`ThreadCardController`) shows the thread's `TimelineModel` of `.thread(root:)` with the root item the conversation
/// shows, so the root shows alone while the thread's window is read (DESIGN.md 3.9, "the root when held"), and the card
/// lays its list out to its rows as it does in the window. Reads go through a counting reader, Core Text work through
/// the text layout's `LayoutWorkMeter`. The milliseconds of the open are the release report's `app.threadOpen` (cold and
/// warm), which fails no run.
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

    @Test func aPickerHoldsTheReplyThenReturnsToTheNewestPage() async throws {
        let room = try RoomId("!pick:example.org")
        let root = try EventId(Self.root(of: room))
        let store = try await ListsStore.make()
        try await Self.seedThread(in: room, replies: 39, store: store)
        let window = TimelineWindow(store: store)
        let timeline = window.timeline
        let model = window.model(of: room, thread: .thread(root: root))
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let row = try #require(timeline.displayed.last?.id)
        let before = try #require(timeline.topOffset(of: row))
        #expect(timeline.jumpPillCount == nil)
        let close = timeline.holdForReaction(on: row)
        let arrivals = Self.replies(1, to: root.rawValue, in: room, from: 39)
        try await store.sync(arrivals)
        let event = try EventId(#require(arrivals.first).id)
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s2"), liveGapSequence: 0)
        _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive([ThreadLiveReply(event: event, root: root)], batch: batch, in: &txn)
        }
        await window.run { timeline.displayedItem(of: event) != nil }
        let held = try #require(timeline.topOffset(of: row))
        #expect(abs(held - before) < 0.5)
        #expect(timeline.jumpPillCount == 1)
        close()
        #expect(timeline.isPinnedToLiveEdge)
        #expect(timeline.jumpPillCount == nil)
        window.close()
        await store.release()
    }

    /// ES-B20 cold: a thread whose caches are empty is opened through the card with the conversation's root item, the
    /// window read held until the root shows alone (a read slower than the root's layout, as a thread of 1,200 replies
    /// is). From the root shown alone to the refresh that shows the replies, the open makes the same reads and the same
    /// layout work for a thread of 120 replies and one of 1,200: each reply of the window measured once off the main
    /// actor and only the first screen of the card the replies fill typeset, before they show, so no reply the card shows
    /// at that refresh lacks its lines; no row measured on the main actor and no read on the main thread.
    @Test func coldThreadOpenMakesTheSameReadsAndLayoutWorkWhateverTheThreadsSize() async throws {
        let store = try await ListsStore.make()
        let small = try RoomId("!smallthread:example.org")
        let large = try RoomId("!largethread:example.org")
        try await Self.seedThread(in: small, replies: 120, store: store)
        try await Self.seedThread(in: large, replies: 1_200, store: store)
        let smallRoot = try await Self.conversationRoot(of: small, store: store)
        let largeRoot = try await Self.conversationRoot(of: large, store: store)

        let smallRun = await ColdThreadOpen.open(smallRoot, in: small, store: store)
        let largeRun = await ColdThreadOpen.open(largeRoot, in: large, store: store)

        #expect(smallRun.rootShownAlone)
        #expect(smallRun.replies == TimelineRows.page.value)
        #expect(largeRun == smallRun)
        #expect(smallRun.readsBeforeReplies == 2)
        #expect(smallRun.measured == smallRun.replies)
        #expect(smallRun.prepared > 0)
        #expect(smallRun.prepared < smallRun.replies)
        #expect(smallRun.typesettings == smallRun.measured + smallRun.prepared)
        #expect(smallRun.visibleReplies > 0)
        #expect(smallRun.blankVisibleReplies == 0, "\(smallRun.blankVisibleReplies) of \(smallRun.visibleReplies) replies shown without their lines")
        #expect(smallRun.measuredOnMainActor == 0)
        #expect(smallRun.readsOnMainThread == 0)
        await store.release()
    }

    /// ES-B20 warm: a thread shown once in the card is warm; opened again through the card with every read held, it
    /// shows its replies at the first refresh, from its warm window and the cached heights and lines, with no read
    /// finished and no Core Text work.
    @Test func warmThreadReopenShowsItsRepliesAtTheFirstRefreshWithNoReadAndNoLayout() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!warmthread:example.org")
        let other = try RoomId("!otherthread:example.org")
        try await Self.seedThread(in: room, replies: 40, store: store)
        try await Self.seedThread(in: other, replies: 40, store: store)
        let roots = [room: try await Self.conversationRoot(of: room, store: store), other: try await Self.conversationRoot(of: other, store: store)]
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work, holding: .threadCard)
        let card = try #require(window.card)
        let composer = ComposerControllerFixture().controller
        let warm = WarmTimelines()
        var firstShown: [[TimelineRowID]] = []
        for shown in [room, other] {
            let model = window.model(of: shown, thread: .thread(root: try EventId(Self.root(of: shown))), warm: warm)
            card.show(try Self.content(of: shown), root: roots[shown], model: model, history: window.pagination, composer: composer)
            window.layout()
            await Self.refresh(window, model: model) {
                ThreadCardWorkTests.replies(in: window.timeline.displayed.map(\.id)) == 40 && window.scheduler.state == .paused
            }
            await window.timeline.tasks.untilRunning(atMost: 0)
            firstShown.append(window.timeline.displayed.map(\.id))
        }
        let before = work.snapshot
        reader.close()

        let model = window.model(of: room, thread: .thread(root: try EventId(Self.root(of: room))), warm: warm)
        card.show(try Self.content(of: room), root: roots[room], model: model, history: window.pagination, composer: composer)
        await window.frames.untilRunning()
        window.frames.refresh()
        let shown = window.timeline.displayed.map(\.id)
        let spent = work.snapshot.since(before)
        reader.open()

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

    /// What the card's header says for the thread of `room`.
    static func content(of room: RoomId) throws -> ThreadCardContent {
        ThreadCardContent(
            room: room, root: try EventId(root(of: room)), roomName: "Thread", kind: .channel, notEncrypted: false, repliesWords: "replies")
    }

    /// The root item of `room`'s thread as the conversation shows it, which the window's `openThread` hands the card: the
    /// conversation opened at the root (its newest rows are thread replies, which it hides), read in a window of its own
    /// whose caches the card's window does not share.
    static func conversationRoot(of room: RoomId, store: ListsStore) async throws -> TimelineItem {
        let conversation = TimelineWindow(store: store)
        let root = try EventId(root(of: room))
        let model = conversation.model(of: room, anchor: .around(root))
        conversation.timeline.show(model, history: conversation.pagination)
        await refresh(conversation, model: model) { conversation.timeline.displayed.contains { $0.id == .item(.event(root)) } }
        let item = conversation.timeline.displayed.first { $0.id == .item(.event(root)) }
        await conversation.timeline.tasks.untilRunning(atMost: 0)
        conversation.close()
        return try #require(item, "the conversation of \(room.rawValue) shows no thread root")
    }

    /// The most refreshes a thread's open runs: a cold open takes a handful (the read, its application, the measured
    /// rows), so a run that keeps asking for more is a defect the test reports instead of waiting on.
    static let refreshLimit = 100

    /// Runs `window`'s refreshes, each followed by a layout pass as the display's would follow it (so the card sizes its
    /// list to the rows it shows), until `done` holds after one. It stops early once nothing can make `done` hold: the
    /// rows query of `model` holds no read (unless `reads` says they are held at the gate, when it waits for none), the
    /// timeline runs no task and the scheduler asks for no refresh, or after `refreshLimit` refreshes; so an open that
    /// never shows its replies fails at once instead of hanging.
    static func refresh(_ window: TimelineWindow, model: TimelineModel, reads: HeldReads = .flowing, until done: () -> Bool) async {
        var refreshes = 0
        while !done(), refreshes < refreshLimit {
            if case .flowing = reads {
                await model.untilQueryRunning(atMost: 1)
            }
            await window.timeline.tasks.untilRunning(atMost: 0)
            guard window.scheduler.state != .paused else {
                return
            }
            window.frames.refresh()
            window.layout()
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

/// What a cold thread open cost from the root shown alone to the replies shown: the rows it showed, the reads it made
/// and its layout work.
struct ColdThreadOpen: Equatable {
    /// Whether the root showed alone before the replies (the root the conversation handed the card).
    let rootShownAlone: Bool
    let replies: Int
    /// Reads started before the replies were shown.
    let readsBeforeReplies: Int
    /// Rows measured off the main actor from the root shown alone to the replies shown.
    let measured: Int
    /// Rows typeset off the main actor in that time.
    let prepared: Int
    /// Core Text typesettings in that time.
    let typesettings: Int
    /// The reply rows the card's viewport shows at the refresh that shows the replies.
    let visibleReplies: Int
    /// Those of them whose text has no lines yet.
    let blankVisibleReplies: Int
    /// Rows measured on the main actor from the root shown alone to the replies shown (the root itself is typeset in
    /// the turn the card opens, so its first frame shows it).
    let measuredOnMainActor: Int
    /// Reads started on the main thread.
    let readsOnMainThread: Int

    /// Opens the thread of `root` (the conversation's root item) in `room` through a thread card in a fresh window with
    /// empty caches, its window read held until the root shows alone, and counts the work until the replies show.
    @MainActor
    static func open(_ root: TimelineItem, in room: RoomId, store: ListsStore) async -> ColdThreadOpen {
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work, holding: .threadCard)
        guard let card = window.card, case .item(.event(let event)) = root.id, let content = try? ThreadCardWorkTests.content(of: room) else {
            return ColdThreadOpen.none
        }
        let model = window.model(of: room, thread: .thread(root: event))
        reader.close()
        card.show(content, root: root, model: model, history: window.pagination, composer: ComposerControllerFixture().controller)
        window.layout()
        await ThreadCardWorkTests.refresh(window, model: model, reads: .held) { !window.timeline.displayed.isEmpty }
        let rootShownAlone = window.timeline.displayed.map(\.id) == [root.id]
        let before = work.snapshot
        reader.open()
        await ThreadCardWorkTests.refresh(window, model: model) { ThreadCardWorkTests.replies(in: window.timeline.displayed.map(\.id)) > 0 }
        let spent = work.snapshot.since(before)
        let visible = Self.visibleReplies(of: window)
        let run = ColdThreadOpen(
            rootShownAlone: rootShownAlone, replies: ThreadCardWorkTests.replies(in: window.timeline.displayed.map(\.id)),
            readsBeforeReplies: reader.reads, measured: spent.count(of: .rowMeasured), prepared: spent.count(of: .rowPrepared),
            typesettings: spent.count(of: .typesetting), visibleReplies: visible.shown, blankVisibleReplies: visible.blank,
            measuredOnMainActor: spent.count(of: .rowMeasuredOnMainActor), readsOnMainThread: reader.readsOnMainThread)
        await window.timeline.tasks.untilRunning(atMost: 0)
        window.close()
        return run
    }

    /// The reply rows of text within the card's viewport, and those whose loaded row view shows no lines: read at once
    /// after the refresh and its layout pass, before any task of the timeline runs, as the display draws them.
    @MainActor
    private static func visibleReplies(of window: TimelineWindow) -> (shown: Int, blank: Int) {
        let timeline = window.timeline
        guard let width = timeline.layoutWidth, let clip = timeline.table.enclosingScrollView?.contentView else {
            return (0, 0)
        }
        let range = timeline.table.rows(in: clip.documentVisibleRect)
        let views = window.rowViews()
        var shown = 0
        var blank = 0
        for index in range.lowerBound..<range.upperBound where timeline.displayed.indices.contains(index) {
            let item = timeline.displayed[index]
            guard ThreadCardWorkTests.replies(in: [item.id]) == 1, window.textLayout.textRow(for: item, width: width) != nil else {
                continue
            }
            shown += 1
            if views[index]?.textView.text == nil {
                blank += 1
            }
        }
        return (shown, blank)
    }

    /// A run that could not open: no card, or a root that is not an event.
    static let none = ColdThreadOpen(
        rootShownAlone: false, replies: 0, readsBeforeReplies: 0, measured: 0, prepared: 0, typesettings: 0, visibleReplies: 0, blankVisibleReplies: 0,
        measuredOnMainActor: 0, readsOnMainThread: 0)
}

/// Whether a refresh loop's reads finish or wait at a closed gate.
enum HeldReads {
    /// They finish: the loop waits for the rows query's reads before each refresh.
    case flowing
    /// They wait at the gate: the loop waits for none.
    case held
}
