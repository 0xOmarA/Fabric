import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Replies of every content kind (`rich_replies.md` lines 9 to 16: since v1.3 any event may reply) and replies inside a
/// thread (`threading.md` 119 to 124: `is_falling_back` false or absent means the `m.in_reply_to` is a real reply), over a
/// real account store: the replying row carries the quote of its target as the store holds it, and a target the store
/// lacks is fetched by ID once.
@MainActor
@Suite(.scratchDirectory)
struct ReplyKindQuoteTests {
    /// The room.
    static let room = try! RoomId("!kinds:example.org")
    /// The reply target.
    static let target = try! EventId("$target")

    /// Bob answers Alice's question with an image: the image row quotes her text.
    @Test func imageReplyCarriesItsQuote() async throws {
        // Arrange
        let store = try await Self.storeWithTarget()
        try await store.sync([
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.bob,
                content: Hoisted.literal1,
                at: 1_700_000_200_000)
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let reply = timeline.content(of: "$reply")?.reply
        await store.release()

        // Assert
        #expect(Self.quotedText(reply) == "lunch at noon?")
        #expect(timeline.content(of: "$reply")?.mediaItem?.kind == .image)
    }

    /// Bob answers with a sticker (`m.sticker` carries relations like a message): the sticker row quotes her text.
    @Test func stickerReplyCarriesItsQuote() async throws {
        // Arrange
        let store = try await Self.storeWithTarget()
        try await store.sync([
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.bob, type: "m.sticker", extra: "",
                content: Hoisted.literal2,
                at: 1_700_000_200_000)
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let reply = timeline.content(of: "$reply")?.reply
        await store.release()

        // Assert
        #expect(Self.quotedText(reply) == "lunch at noon?")
        #expect(timeline.content(of: "$reply")?.mediaItem?.kind == .sticker)
    }

    /// Bob answers with a location: the location row quotes her text.
    @Test func locationReplyCarriesItsQuote() async throws {
        // Arrange
        let store = try await Self.storeWithTarget()
        try await store.sync([
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.bob,
                content: #"{"msgtype":"m.location","body":"The usual place","geo_uri":"geo:51.5,-0.12","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#,
                at: 1_700_000_200_000)
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let content = timeline.content(of: "$reply")
        await store.release()

        // Assert
        #expect(Self.quotedText(content?.reply) == "lunch at noon?")
        guard case .location(let location)? = content else {
            Issue.record("the reply is not a location row: \(String(describing: content))")
            return
        }
        #expect(location.geoUri == "geo:51.5,-0.12")
    }

    /// Bob answers with a poll: the poll row quotes her text.
    @Test func pollReplyCarriesItsQuote() async throws {
        // Arrange
        let store = try await Self.storeWithTarget()
        try await store.sync([
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.bob, type: "m.poll.start", extra: "",
                content: #"{"m.text":"Where?","m.poll":{"kind":"m.disclosed","max_selections":1,"question":{"m.text":"Where?"},"answers":[{"m.id":"a","m.text":"Park"}]},"m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#,
                at: 1_700_000_200_000)
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let content = timeline.content(of: "$reply")
        await store.release()

        // Assert
        #expect(Self.quotedText(content?.reply) == "lunch at noon?")
        guard case .poll(let poll)? = content else {
            Issue.record("the reply is not a poll row: \(String(describing: content))")
            return
        }
        #expect(poll.question == UserText("Where?"))
    }

    /// Only Bob's image reply is stored: its quote is a loading placeholder, the model fetches the target once by ID, and
    /// the quote then resolves to Alice's text.
    @Test func mediaReplyToUnstoredEventFetchesTheTargetOnce() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Kinds", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.bob,
                content: Hoisted.literal3,
                at: 1_700_000_200_000)
        ])
        let server = ScriptedEventServer(events: [
            Self.target:
                #"{"event_id":"$target","room_id":"!kinds:example.org","type":"m.room.message","sender":"@alice:example.org","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"lunch at noon?"}}"#
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room, events: store.loader(server: server))
        let placeholder = timeline.content(of: "$reply")?.reply
        await timeline.frames.run { Self.quoted(timeline.content(of: "$reply")?.reply)?.target != .missing(.fetching) }
        let resolved = timeline.content(of: "$reply")?.reply
        await store.release()

        // Assert
        #expect(Self.quoted(placeholder)?.event == Self.target)
        #expect(Self.quoted(placeholder)?.target == .missing(.fetching))
        #expect(Self.quotedText(resolved) == "lunch at noon?")
        #expect(server.fetches(of: Self.target) == 1)
        #expect(timeline.events == ["$reply"])
    }

    /// A reply inside a thread with no `is_falling_back` member quotes the thread message it names; the thread's
    /// fallback reply (`threadFallbackReplyQuotesNothing`) quotes nothing, so the two together fail when the flag check
    /// or the thread check is dropped.
    @Test func inThreadReplyWithoutFallbackFlagQuotesItsTarget() async throws {
        // Arrange
        let store = try await Self.storeWithThread(
            reply: #"{"msgtype":"m.text","body":"yes, that one","m.relates_to":{"rel_type":"m.thread","event_id":"$root","m.in_reply_to":{"event_id":"$q"}}}"#)

        // Act
        let thread = await TimelineProbe.open(store, room: Self.room, thread: .thread(root: try EventId("$root")))
        let reply = thread.content(of: "$inthread")?.reply
        await store.release()

        // Assert
        #expect(Self.quotedText(reply) == "the blue one?")
        if case .to(let quote)? = reply {
            #expect(quote.event == (try EventId("$q")))
        }
    }

    /// The same reply with `is_falling_back: false` quotes the thread message too.
    @Test func inThreadReplyWithFallbackFalseQuotesItsTarget() async throws {
        // Arrange
        let store = try await Self.storeWithThread(
            reply: #"{"msgtype":"m.text","body":"yes, that one","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":false,"m.in_reply_to":{"event_id":"$q"}}}"#)

        // Act
        let thread = await TimelineProbe.open(store, room: Self.room, thread: .thread(root: try EventId("$root")))
        let reply = thread.content(of: "$inthread")?.reply
        await store.release()

        // Assert
        #expect(Self.quotedText(reply) == "the blue one?")
        if case .to(let quote)? = reply {
            #expect(quote.event == (try EventId("$q")))
        }
    }

    /// A store with the room joined and Alice's target stored.
    static func storeWithTarget() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Kinds", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([TestMessage("$target", in: room, body: "lunch at noon?", at: 1_700_000_100_000)])
        return store
    }

    /// A store with a thread on `$root`: Alice's in-thread question `$q`, then Bob's in-thread message `$inthread` with
    /// `reply` as its content, both appended to the thread's order as the sync merge appends them.
    static func storeWithThread(reply: String) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Kinds", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: room, body: "which jumper?", at: 1_700_000_100_000),
            TestMessage(
                "$q", in: room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"the blue one?","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
                at: 1_700_000_150_000),
            TestMessage("$inthread", in: room, from: PresentationStore.bob, content: reply, at: 1_700_000_200_000),
        ])
        let root = try EventId("$root")
        let replies = [ThreadLiveReply(event: try EventId("$q"), root: root), ThreadLiveReply(event: try EventId("$inthread"), root: root)]
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive(replies, batch: batch, in: &txn) }
        return store
    }

    /// The quote of a reply mark.
    static func quoted(_ reply: ReplyMark?) -> ReplyQuote? {
        guard case .to(let quote)? = reply else {
            return nil
        }
        return quote
    }

    /// The plain text a reply mark quotes, when its target is a shown text message.
    static func quotedText(_ reply: ReplyMark?) -> String? {
        guard case .to(let quote)? = reply, case .shown(.message(let message)) = quote.target else {
            return nil
        }
        return VisibleText.of(message.document)
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum Hoisted {
    /// A fixture text.
    static let literal1 = #"{"msgtype":"m.image","body":"cat.png","url":"mxc://example.org/cat","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#
    /// A fixture text.
    static let literal2 = #"{"body":"thumbs up","url":"mxc://example.org/thumb","info":{"w":64,"h":64,"mimetype":"image/png"},"m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#
    /// A fixture text.
    static let literal3 = #"{"msgtype":"m.image","body":"cat.png","url":"mxc://example.org/cat","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#
}
