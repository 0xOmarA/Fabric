import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Replies over a real account store (DC 8.6, 8.8): a reply's row quotes its target as the store holds it, and a target
/// the store lacks is fetched by ID through DC's `EventLoader` (here over a scripted homeserver), after which the quote
/// resolves at the next frame; a remembered 404 is never asked for again.
@MainActor
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct ReplyQuoteTests {
    /// The room.
    static let room = try! RoomId("!replies:example.org")
    /// The reply target.
    static let target = try! EventId("$target")

    /// Alice's target and Bob's reply to it are both stored: the reply quotes Alice's text and nothing is fetched.
    @Test func replyToStoredMessageQuotesItsTextWithoutFetching() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Replies", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([TestMessage("$target", in: Self.room, body: "lunch at noon?", at: 1_700_000_100_000), Self.reply(at: 1_700_000_200_000)])
        let frames = TestFrames()
        let fetches = RecordingFetches()

        // Act
        let timeline = TimelineModel(context: store.timelineContext(frames: frames, events: fetches), room: Self.room, thread: .main)
        await frames.run { timeline.statistics.applications == 1 }
        let quote = Self.quote(in: timeline)
        await store.release()

        // Assert
        #expect(quote?.event == Self.target)
        #expect(Self.document(of: quote) == RichContent.document(plainBody: "lunch at noon?"))
        #expect(Self.sender(of: quote) == PresentationStore.alice)
        #expect(fetches.requests.isEmpty)
    }

    /// Only Bob's reply is stored: the quote is a loading placeholder, the model fetches the target once by ID, and the
    /// fetched (unplaced) target then shows in the quote while the timeline still holds only the reply.
    @Test func replyToUnstoredEventFetchesItOnceAndTheQuoteResolves() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Replies", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([Self.reply(at: 1_700_000_200_000)])
        let server = ScriptedEventServer(events: [Self.target: Self.targetJSON])
        let frames = TestFrames()

        // Act
        let timeline = TimelineModel(context: store.timelineContext(frames: frames, events: store.loader(server: server)), room: Self.room, thread: .main)
        await frames.run { timeline.statistics.applications == 1 }
        let placeholder = Self.quote(in: timeline)?.target
        await frames.run { if case .shown = Self.quote(in: timeline)?.target { true } else { false } }
        let resolved = Self.quote(in: timeline)
        let events = timeline.rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
        await store.release()

        // Assert
        #expect(placeholder == .missing(.fetching))
        #expect(Self.document(of: resolved) == RichContent.document(plainBody: "lunch at noon?"))
        #expect(Self.sender(of: resolved) == PresentationStore.alice)
        #expect(server.fetches(of: Self.target) == 1)
        #expect(events == [try EventId("$reply")])
    }

    /// The server does not have the target: the quote says not found, and a second timeline over the same store shows
    /// that at once without asking the server again (the negative cache, DC 8.8).
    @Test func replyToEventTheServerLacksSaysNotFoundAndIsNotAskedAgain() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Replies", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([Self.reply(at: 1_700_000_200_000)])
        let server = ScriptedEventServer(events: [:])
        let loader = store.loader(server: server)
        let frames = TestFrames()
        let first = TimelineModel(context: store.timelineContext(frames: frames, events: loader), room: Self.room, thread: .main)
        await frames.run { Self.quote(in: first)?.target == .missing(.notFound) }

        // Act
        let fetches = RecordingFetches()
        let second = TimelineModel(context: store.timelineContext(frames: frames, events: fetches), room: Self.room, thread: .main)
        await frames.run { second.statistics.applications == 1 }
        let shown = Self.quote(in: second)?.target
        await store.release()

        // Assert
        #expect(shown == .missing(.notFound))
        #expect(server.fetches(of: Self.target) == 1)
        #expect(fetches.requests.isEmpty)
    }

    /// A thread reply's `m.in_reply_to` that is only the fallback for clients without threads (`is_falling_back`) is
    /// not a reply: the thread's row quotes nothing, although the fallback names the stored root. The reply is appended
    /// to the thread's order as the sync merge appends it (`ThreadOrder.appendLive`).
    @Test func threadFallbackReplyQuotesNothing() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Replies", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "shall we meet?", at: 1_700_000_100_000),
            TestMessage(
                "$inthread", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"in the thread","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
                at: 1_700_000_200_000),
        ])
        let reply = ThreadLiveReply(event: try EventId("$inthread"), root: try EventId("$root"))
        let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive([reply], batch: batch, in: &txn) }
        let frames = TestFrames()
        let fetches = RecordingFetches()

        // Act
        let thread = TimelineModel(
            context: store.timelineContext(frames: frames, events: fetches), room: Self.room, thread: .thread(root: try EventId("$root")))
        await frames.run { thread.statistics.applications == 1 }
        let marks = thread.rows.compactMap { row -> ReplyMark? in if case .message(let message) = row.content { message.reply } else { nil } }
        await store.release()

        // Assert
        #expect(marks == [.none])
        #expect(fetches.requests.isEmpty)
    }

    /// Bob's reply to `$target`.
    static func reply(at timestamp: Int64) -> TestMessage {
        TestMessage(
            "$reply", in: room, from: PresentationStore.bob,
            content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#, at: timestamp)
    }

    /// The target as the server returns it.
    static var targetJSON: String {
        #"{"event_id":"$target","room_id":"!replies:example.org","type":"m.room.message","sender":"@alice:example.org","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"lunch at noon?"}}"#
    }

    /// The quote of the timeline's first reply row.
    static func quote(in timeline: TimelineModel) -> ReplyQuote? {
        for row in timeline.rows {
            if case .message(let message) = row.content, case .to(let quote) = message.reply {
                return quote
            }
        }
        return nil
    }

    /// The document a quote shows, if its target is a shown message.
    static func document(of quote: ReplyQuote?) -> RichDocument? {
        if case .shown(.message(let message))? = quote?.target { message.document } else { nil }
    }

    /// The sender a quote shows, if its target is a shown message.
    static func sender(of quote: ReplyQuote?) -> UserId? {
        if case .shown(.message(let message))? = quote?.target { message.header.sender } else { nil }
    }
}
