import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Threads over a real account store (ES 1.8.2; DC 8.5): the thread list from DC's summaries, and thread replies kept
/// out of the main timeline.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct ThreadListTests {
    /// The room.
    static let room = try! RoomId("!threads:example.org")

    /// A root with two replies: the thread list shows the root's message with two replies and the second reply as the
    /// latest, and the main timeline shows the root (marked as a thread root) but neither reply.
    @Test func threadListShowsRootsAndMainTimelineHidesReplies() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "shall we meet?", at: 1_700_000_100_000),
            Self.reply("$reply1", body: "tuesday", at: 1_700_000_200_000),
            Self.reply("$reply2", body: "works for me", at: 1_700_000_300_000),
        ])
        let frames = TestFrames()
        let context = store.timelineContext(frames: frames)

        // Act
        let threads = ThreadListModel(
            room: Self.room, account: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames, formatter: context.formatter,
            pagination: AnsweringPagination(result: .threadListed(ThreadListPage(roots: [], next: nil))))
        let main = TimelineModel(context: context, room: Self.room, thread: .main)
        await frames.run { threads.statistics.applications == 1 && main.statistics.applications == 1 }
        guard case .loaded(let list) = threads.content else {
            Issue.record("the thread list did not load")
            return
        }
        let mainEvents = main.rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
        let rootRow = main.rows.first { $0.id == .item(.event(try! EventId("$root"))) }

        // Assert
        #expect(list.items.map(\.id) == [try EventId("$root")])
        #expect(list.items.first?.replies == .exact(2))
        #expect(list.items.first?.latest == (try EventId("$reply2")))
        #expect(list.items.first.map { Self.document(of: $0.root) } == RichContent.document(plainBody: "shall we meet?"))
        #expect(mainEvents == [try EventId("$root")])
        #expect(rootRow.flatMap { Self.thread(of: $0.content) } == .root(replies: .exact(2), participation: .no))
        await store.release()
    }

    /// DC 8.5 "Filling": a thread view whose oldest row is a thread gap (the thread was new to the store when its reply
    /// arrived) asks the pagination controller for a thread-gap demand of that gap, never a room gap demand: thread gaps
    /// have their own rowids, so the same number read as a room gap named an unrelated gap of the room, or none.
    @Test func threadViewAsksForItsThreadGapNotARoomGap() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        try await store.syncLimited([TestMessage("$root", in: Self.room, body: "shall we meet?", at: 1_700_000_100_000)], prevBatch: "t1")
        try await store.sync([Self.reply("$reply1", body: "tuesday", at: 1_700_000_200_000)])
        let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s9"), liveGapSequence: 0)
        let reply = ThreadLiveReply(event: try EventId("$reply1"), root: try EventId("$root"))
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive([reply], batch: batch, in: &txn) }
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let thread = TimelineModel(
            context: store.timelineContext(frames: frames, pagination: pagination), room: Self.room, thread: .thread(root: try EventId("$root")))
        await frames.run { thread.statistics.applications == 1 }
        guard case .gap(let item) = thread.rows.first?.content, case .thread(let gap) = item.gap else {
            Issue.record("the thread view does not start with a thread gap: \(thread.rows.map(\.id))")
            return
        }

        // Act
        thread.loadOlder()
        let inFlight = thread.backward
        await pagination.untilWaiting()
        pagination.releaseAll(with: .threadFailing(gap, .connectivity))
        await untilChanged({ thread.backward }, from: inFlight)

        // Assert
        #expect(thread.rows.first?.id == .item(.threadGap(gap)))
        #expect(inFlight == .loading(.thread(gap)))
        #expect(pagination.demands == [.threadGap(gap, targetReplies: try VisibleItemTarget(30))])
        #expect(thread.backward == .failing(.thread(gap), .connectivity))
        await store.release()
    }

    /// DC 8.5 "Thread list": opening the list asks for the server's newest page of threads; when that page names a next
    /// one, `loadMore()` asks for it, and after the last page it asks for nothing more.
    @Test func threadListAsksForTheServersPagesInTurn() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        let frames = TestFrames()
        let pagination = RecordingPagination()
        let next = try PaginationToken("threads-page-2")
        let threads = ThreadListModel(
            room: Self.room, account: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: store.timelineContext(frames: frames).formatter, pagination: pagination)
        await pagination.untilWaiting()
        let opening = threads.serverList
        pagination.releaseAll(with: .threadListed(ThreadListPage(roots: [try EventId("$root")], next: next)))
        await untilChanged({ threads.serverList }, from: opening)
        let afterFirst = threads.serverList

        // Act
        threads.loadMore()
        threads.loadMore()
        await pagination.untilWaiting()
        pagination.releaseAll(with: .threadListed(ThreadListPage(roots: [], next: nil)))
        await untilChanged({ threads.serverList }, from: .loading(from: next))
        threads.loadMore()

        // Assert
        #expect(opening == .loading(from: nil))
        #expect(afterFirst == .waiting(from: next))
        #expect(pagination.demands == [.threadList(Self.room, from: nil), .threadList(Self.room, from: next)])
        #expect(threads.serverList == .complete)
        await store.release()
    }

    /// A thread reply of `$root`.
    static func reply(_ id: String, body: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }

    /// The document a thread root shows, if it is a message.
    static func document(of root: ThreadRootContent) -> RichDocument? {
        if case .shown(.message(let message)) = root { message.document } else { nil }
    }

    /// The thread mark of a timeline row, if it is a message.
    static func thread(of content: TimelineItemContent) -> ThreadMark? {
        if case .message(let message) = content { message.header.thread } else { nil }
    }
}
