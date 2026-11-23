import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Threads over a real account store (ES 1.8.2; DC 8.5): the thread list from DC's summaries, and thread replies kept
/// out of the main timeline.
@MainActor
@Suite(.scratchDirectory)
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
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: context.formatter,
            history: ScriptedThreadHistory([.notOwned]), events: RecordingFetches(), clock: ManualClock())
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

    /// A late joiner holds two replies of a thread but not its root (C89): the list shows the thread with a loading
    /// placeholder for the root, fetches the root once by ID, and then shows the fetched root's message.
    @Test func threadWithUnstoredRootShowsPlaceholderThenFetchedRoot() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        try await store.sync([Self.reply("$reply1", body: "tuesday", at: 1_700_000_200_000), Self.reply("$reply2", body: "works for me", at: 1_700_000_300_000)])
        let root = try EventId("$root")
        let server = ScriptedEventServer(events: [
            root: #"{"event_id":"$root","room_id":"!threads:example.org","type":"m.room.message","sender":"@alice:example.org","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"shall we meet?"}}"#
        ])
        let frames = TestFrames()
        let context = store.timelineContext(frames: frames)

        // Act
        let threads = ThreadListModel(
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: context.formatter,
            history: ScriptedThreadHistory([.notOwned]), events: store.loader(server: server), clock: ManualClock())
        await frames.run { threads.statistics.applications == 1 }
        let placeholder = Self.items(of: threads).first?.root
        await frames.run { if case .shown = Self.items(of: threads).first?.root { true } else { false } }
        let resolved = Self.items(of: threads).first
        await store.release()

        // Assert
        #expect(placeholder == .missing(.fetching))
        #expect(resolved?.id == root)
        #expect(resolved?.replies == .exact(2))
        #expect(resolved.map { Self.document(of: $0.root) } == RichContent.document(plainBody: "shall we meet?"))
        #expect(server.fetches(of: root) == 1)
    }

    /// The threads a list shows, none before its first application.
    static func items(of threads: ThreadListModel) -> [ThreadListItem] {
        if case .loaded(let output) = threads.content { output.items } else { [] }
    }

    /// DC 8.5 "Thread list": opening the list asks the server's thread list from the most recent thread and follows
    /// `next_batch` until it fetched a page of rows (two pages of 50), never asking for the third page.
    @Test func openingTheListFetchesServerPagesUntilAPageOfRows() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        let first = try PaginationToken("threads-1")
        let second = try PaginationToken("threads-2")
        let history = ScriptedThreadHistory([
            .stored(FabricSync.ThreadListPage(roots: try Self.roots(50, from: 0), next: first)),
            .stored(FabricSync.ThreadListPage(roots: try Self.roots(50, from: 50), next: second)),
            .stored(FabricSync.ThreadListPage(roots: try Self.roots(1, from: 100), next: nil)),
        ])
        let frames = TestFrames()

        // Act
        let threads = ThreadListModel(
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: store.timelineContext(frames: frames).formatter, history: history, events: RecordingFetches(), clock: ManualClock())
        await untilChanged({ threads.fetch }, from: .fetching)

        // Assert
        #expect(threads.fetch == .complete(pages: 2))
        #expect(history.requests == [nil, first])
        await store.release()
    }

    /// The server's last page (no `next_batch`) ends the fetch after one request.
    @Test func serverListEndsAtItsLastPage() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        let history = ScriptedThreadHistory([
            .stored(FabricSync.ThreadListPage(roots: try Self.roots(3, from: 0), next: nil)), .stored(FabricSync.ThreadListPage(roots: try Self.roots(3, from: 3), next: nil)),
        ])
        let frames = TestFrames()

        // Act
        let threads = ThreadListModel(
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: store.timelineContext(frames: frames).formatter, history: history, events: RecordingFetches(), clock: ManualClock())
        await untilChanged({ threads.fetch }, from: .fetching)

        // Assert
        #expect(threads.fetch == .complete(pages: 1))
        #expect(history.requests == [nil])
        await store.release()
    }

    /// While another process owns the account the first request answers `notOwned` and the fetch stops there; the
    /// list keeps showing the store's threads.
    @Test func anotherOwnerStopsTheServerFetch() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        let history = ScriptedThreadHistory([.notOwned, .stored(FabricSync.ThreadListPage(roots: try Self.roots(3, from: 0), next: nil))])
        let frames = TestFrames()

        // Act
        let threads = ThreadListModel(
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: store.timelineContext(frames: frames).formatter, history: history, events: RecordingFetches(), clock: ManualClock())
        await untilChanged({ threads.fetch }, from: .fetching)

        // Assert
        #expect(threads.fetch == .stopped(.notOwned))
        #expect(history.requests == [nil])
        await store.release()
    }

    /// `count` root IDs numbered from `start`.
    static func roots(_ count: Int, from start: Int) throws -> [EventId] {
        try (start..<(start + count)).map { try EventId("$root\($0)") }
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
        #expect(pagination.demands == [.threadGap(gap, targetReplies: try VisibleItemTarget(TimelineModel.pageTarget))])
        #expect(thread.backward == .failing(.thread(gap), .connectivity))
        await store.release()
    }

    /// The Threads tab's card names who took part (R8): the root's sender, each replier once in the order of their
    /// first reply, by their names in the room, and the account apart, as "you". Alice roots; the account replies, then
    /// Bob, then Alice: the card's people are Alice and Bob, with the account.
    @Test func aCardNamesItsPeopleByTheirNamesAndTheAccountAsYou() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice, PresentationStore.bob])
        let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}"#
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "shall we meet?", at: 1_700_000_100_000),
            TestMessage("$mine", in: Self.room, from: PresentationStore.me, content: #"{"msgtype":"m.text","body":"tuesday",\#(relation)}"#, at: 1_700_000_200_000),
            TestMessage("$bobs", in: Self.room, from: PresentationStore.bob, content: #"{"msgtype":"m.text","body":"works",\#(relation)}"#, at: 1_700_000_300_000),
            Self.reply("$alices", body: "great", at: 1_700_000_400_000),
        ])
        let frames = TestFrames()
        let context = store.timelineContext(frames: frames)

        // Act
        let threads = ThreadListModel(
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: context.formatter,
            history: ScriptedThreadHistory([.notOwned]), events: RecordingFetches(), clock: ManualClock(), cardReplies: 1)
        await frames.run { threads.statistics.applications == 1 }
        guard case .loaded(let list) = threads.content else {
            Issue.record("the thread list did not load")
            await store.release()
            return
        }

        // Assert
        #expect(list.cards.map { $0.people.map(\.user) } == [[PresentationStore.alice, PresentationStore.bob]])
        #expect(list.cards.map { $0.people.map { $0.name?.revealForDisplay() } } == [["Alice", "Bob"]])
        #expect(list.cards.map(\.withYou) == [true])
        await store.release()
    }

    /// "Show N more replies" expands a card in place (R8): a thread of five replies shows its newest one and four
    /// hidden; asked for more, the card shows all five, oldest first, and none hidden, read from the store alone (no
    /// root fetch, no server page). Another thread's card keeps its one reply.
    @Test func showMoreRepliesExpandsOneCardInPlaceFromTheStore() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Threads", members: [PresentationStore.alice])
        let other = #""m.relates_to":{"rel_type":"m.thread","event_id":"$other","is_falling_back":true,"m.in_reply_to":{"event_id":"$other"}}"#
        try await store.sync(
            [TestMessage("$root", in: Self.room, body: "shall we meet?", at: 1_700_000_100_000)]
                + (1...5).map { Self.reply("$r\($0)", body: "reply \($0)", at: 1_700_000_200_000 + Int64($0) * 1_000) }
                + [
                    TestMessage("$other", in: Self.room, body: "lunch?", at: 1_700_000_100_500),
                    TestMessage("$o1", in: Self.room, from: PresentationStore.alice, content: #"{"msgtype":"m.text","body":"noon",\#(other)}"#, at: 1_700_000_150_000),
                    TestMessage("$o2", in: Self.room, from: PresentationStore.alice, content: #"{"msgtype":"m.text","body":"one",\#(other)}"#, at: 1_700_000_160_000),
                ])
        try await ServerNoticeThreadTests.append((1...5).map { "$r\($0)" }, toThreadOf: "$root", in: Self.room, store: store)
        try await ServerNoticeThreadTests.append(["$o1", "$o2"], toThreadOf: "$other", in: Self.room, store: store)
        let frames = TestFrames()
        let context = store.timelineContext(frames: frames)
        let fetches = RecordingFetches()
        let threads = ThreadListModel(
            room: Self.room, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: context.formatter,
            history: ScriptedThreadHistory([.notOwned]), events: fetches, clock: ManualClock(), cardReplies: 1)
        await frames.run { threads.statistics.applications == 1 }
        let root = try EventId("$root")
        let before = Self.card(root, of: threads)

        // Act
        let expanded = threads.showMoreReplies(of: root)
        if expanded {
            await frames.run { threads.statistics.applications == 2 }
        }
        let after = Self.card(root, of: threads)
        let otherCard = Self.card(try EventId("$other"), of: threads)

        // Assert
        #expect(expanded)
        #expect(before.map(Self.replyEvents) == ["$r5"])
        #expect(before?.hidden == 4)
        #expect(after.map(Self.replyEvents) == ["$r1", "$r2", "$r3", "$r4", "$r5"])
        #expect(after?.hidden == 0)
        #expect(otherCard.map(Self.replyEvents) == ["$o2"])
        #expect(fetches.requests.isEmpty)
        await store.release()
    }

    /// The card of `root` in `threads`' content.
    static func card(_ root: EventId, of threads: ThreadListModel) -> ThreadsTabCard? {
        threads.content.cards.first { $0.id == root }
    }

    /// The events of a card's replies, in order, without the read marker.
    static func replyEvents(_ card: ThreadsTabCard) -> [String] {
        card.replies.compactMap { item in if case .item(.event(let event)) = item.id { event.rawValue } else { nil } }
    }

    /// A thread reply of `$root`.
    static func reply(_ id: String, body: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }

    /// The document a thread root shows, if it is a message.
    static func document(of root: ReferencedEvent) -> RichDocument? {
        if case .shown(.message(let message)) = root { message.document } else { nil }
    }

    /// The thread mark of a timeline row, if it is a message.
    static func thread(of content: TimelineItemContent) -> ThreadMark? {
        if case .message(let message) = content { message.header.thread } else { nil }
    }
}

/// A server thread list that answers each request with the next scripted result and records the tokens asked for.
final class ScriptedThreadHistory: ThreadHistoryRequesting {
    /// The scripted results, in order.
    private let results: [ThreadHistoryResult]
    /// The tokens asked for so far.
    private let asked = Mutex<[PaginationToken?]>([])

    /// A list answering `results` in order (`notOwned` once they run out).
    init(_ results: [ThreadHistoryResult]) {
        self.results = results
    }

    /// The tokens asked for so far, in order.
    var requests: [PaginationToken?] {
        asked.withLock { $0 }
    }

    /// Records `token` and answers the next scripted result.
    func threadList(of room: RoomId, from token: PaginationToken?) async -> ThreadHistoryResult {
        let index = asked.withLock { asked in
            asked.append(token)
            return asked.count - 1
        }
        return index < results.count ? results[index] : .notOwned
    }
}
