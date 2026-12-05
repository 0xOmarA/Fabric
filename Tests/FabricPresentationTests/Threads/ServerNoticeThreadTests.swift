import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Server notices on the thread surfaces (DC 9.9, 11.4; spec `server_notices.md`): the thread list and a thread's
/// timeline read the room's tag in their own snapshot (each listed root's `ThreadRoot.serverNotices`, the thread page's
/// `TimelinePage.serverNotices`), so an `m.server_notice` message has the server-notice style only in the room tagged
/// `m.server_notice` and is hidden in any other room, as the main timeline does.
@MainActor
@Suite(.scratchDirectory)
struct ServerNoticeThreadTests {
    /// The room tagged `m.server_notice`.
    static let notices = ServerNoticeTimelineTests.notices
    /// A room without the tag.
    static let group = ServerNoticeTimelineTests.group

    /// A server notice from Alice as the root of a thread in each room: the untagged room's thread list does not show
    /// the root, the tagged room's shows it with the server-notice style.
    @Test func serverNoticeThreadRootHasTheServerNoticeStyleOnlyInTheTaggedRoom() async throws {
        // Arrange
        let store = try await ServerNoticeTimelineTests.prepared()
        try await store.sync([
            Self.notice("$groot", in: Self.group, at: 1_700_000_100_000), Self.reply("$greply", to: "$groot", in: Self.group, at: 1_700_000_200_000),
            Self.notice("$nroot", in: Self.notices, at: 1_700_000_100_000), Self.reply("$nreply", to: "$nroot", in: Self.notices, at: 1_700_000_200_000),
        ])
        let frames = TestFrames()
        let formatter = store.timelineContext(frames: frames).formatter

        // Act
        let untagged = ThreadListModel(
            room: Self.group, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: formatter,
            history: ScriptedThreadHistory([.notOwned]), events: RecordingFetches(), clock: ManualClock())
        let tagged = ThreadListModel(
            room: Self.notices, own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: formatter,
            history: ScriptedThreadHistory([.notOwned]), events: RecordingFetches(), clock: ManualClock())
        await frames.run { untagged.statistics.applications == 1 && tagged.statistics.applications == 1 }
        let untaggedItems = ThreadListTests.items(of: untagged)
        let taggedItems = ThreadListTests.items(of: tagged)

        // Assert
        #expect(untaggedItems.map(\.id) == [try EventId("$groot")])
        #expect(untaggedItems.first?.root == .notShown)
        #expect(taggedItems.map(\.id) == [try EventId("$nroot")])
        #expect(taggedItems.first.flatMap { Self.style(of: $0.root) } == .serverNotice)
        await store.release()
    }

    /// A server notice from Alice inside a thread of each room: the untagged room's thread timeline shows only the
    /// text reply, the tagged room's shows the notice with the server-notice style.
    @Test func serverNoticeInsideAThreadHasTheServerNoticeStyleOnlyInTheTaggedRoom() async throws {
        // Arrange
        let store = try await ServerNoticeTimelineTests.prepared()
        try await store.sync([
            TestMessage("$groot", in: Self.group, body: "shall we meet?", at: 1_700_000_100_000),
            Self.reply("$gtext", to: "$groot", in: Self.group, at: 1_700_000_200_000),
            Self.reply("$gnotice", to: "$groot", in: Self.group, content: ServerNoticeTimelineTests.notice, at: 1_700_000_300_000),
            TestMessage("$nroot", in: Self.notices, body: "about your usage", at: 1_700_000_100_000),
            Self.reply("$nnotice", to: "$nroot", in: Self.notices, content: ServerNoticeTimelineTests.notice, at: 1_700_000_300_000),
        ])
        try await Self.append(["$gtext", "$gnotice"], toThreadOf: "$groot", in: Self.group, store: store)
        try await Self.append(["$nnotice"], toThreadOf: "$nroot", in: Self.notices, store: store)
        let frames = TestFrames()

        // Act
        let untagged = TimelineModel(context: store.timelineContext(frames: frames), room: Self.group, thread: .thread(root: try EventId("$groot")))
        let tagged = TimelineModel(context: store.timelineContext(frames: frames), room: Self.notices, thread: .thread(root: try EventId("$nroot")))
        await frames.run { untagged.statistics.applications == 1 && tagged.statistics.applications == 1 }
        let untaggedStyles = ServerNoticeTimelineTests.styles(of: untagged)
        let taggedStyles = ServerNoticeTimelineTests.styles(of: tagged)

        // Assert
        #expect(untaggedStyles == [try EventId("$gtext"): .text])
        #expect(taggedStyles == [try EventId("$nnotice"): .serverNotice])
        await store.release()
    }

    /// A server notice from Alice in `room`.
    static func notice(_ id: String, in room: RoomId, at timestamp: Int64) -> TestMessage {
        TestMessage(id, in: room, from: PresentationStore.alice, content: ServerNoticeTimelineTests.notice, at: timestamp)
    }

    /// Alice's thread reply to `root` in `room`: a text message, or `content`'s message kind.
    static func reply(_ id: String, to root: String, in room: RoomId, content: String? = nil, at timestamp: Int64) -> TestMessage {
        let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}"#
        let body = content.map { String($0.dropLast()) } ?? #"{"msgtype":"m.text","body":"in thread""#
        return TestMessage(id, in: room, from: PresentationStore.alice, content: body + "," + relation + "}", at: timestamp)
    }

    /// Appends `replies` to the order of `root`'s thread as the sync merge does (`ThreadOrder.appendLive`).
    static func append(_ replies: [String], toThreadOf root: String, in room: RoomId, store: PresentationStore) async throws {
        let rootId = try EventId(root)
        let live = try replies.map { reply in ThreadLiveReply(event: try EventId(reply), root: rootId) }
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive(live, batch: batch, in: &txn) }
    }

    /// The style a thread root shows with, if it is a message.
    static func style(of root: ReferencedEvent) -> MessageStyle? {
        if case .shown(.message(let message)) = root { message.style } else { nil }
    }
}
