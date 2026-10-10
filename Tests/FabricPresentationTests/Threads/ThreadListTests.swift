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
            events: RecordingFetches())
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
            room: Self.room, account: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames, formatter: context.formatter,
            events: store.loader(server: server))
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
