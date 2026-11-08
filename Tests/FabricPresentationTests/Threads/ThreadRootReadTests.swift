import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The thread card's root and the rich reply's quote as the store gives them (DESIGN.md 3.9, C52, C54): a thread window
/// reads its root beside its rows in the same snapshot, so a new reply, a reaction and a removal show on the card's root
/// as they commit; a quote of a message from someone the account blocked shows nothing of it.
@MainActor
@Suite(.scratchDirectory)
struct ThreadRootReadTests {
    /// The room.
    nonisolated static let room = try! RoomId("!rootread:example.org")
    /// A member the account blocks in one test.
    nonisolated static let carol = try! UserId("@carol:example.org")

    /// The thread window's root carries the thread's reply count; after a second reply and a reaction on the root commit,
    /// the root says two replies and holds the reaction; after the root is removed it is the removal row.
    @Test func threadRootFollowsRepliesReactionsAndRemoval() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Root", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "where should we meet?", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(
            context: store.timelineContext(frames: frames), room: Self.room, thread: .thread(root: try EventId("$root")))
        await frames.run { model.statistics.applications == 1 }
        let opened = Self.root(of: model)

        // Act
        try await store.sync([
            Self.reply("$r2", from: PresentationStore.alice, at: 1_700_000_120_000),
            TestMessage.reaction("$like", to: "$root", key: "👍", in: Self.room, from: PresentationStore.bob, at: 1_700_000_130_000),
        ])
        await frames.run { model.statistics.applications == 2 }
        let answered = Self.root(of: model)
        try await store.sync([TestMessage.redaction("$remove", of: "$root", in: Self.room, at: 1_700_000_140_000)])
        await frames.run { model.statistics.applications == 3 }
        let removed = model.threadRoot

        // Assert
        #expect(opened?.thread == .root(replies: .exact(1), participation: .no))
        #expect(answered?.thread == .root(replies: .exact(2), participation: .no))
        #expect(answered?.reactions.map(\.key) == ["👍"])
        guard case .read(let item?) = removed, case .redacted = item.content else {
            Issue.record("the removed root is \(String(describing: removed))")
            await store.release()
            return
        }
        await store.release()
    }

    /// Alice answers bob's message and carol's; the account blocked carol: the reply to bob quotes bob's words, the reply
    /// to carol quotes nothing of carol's message, only that its sender is blocked.
    @Test func quoteOfABlockedSendersMessageShowsNothingOfIt() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Root", members: [PresentationStore.alice, PresentationStore.bob, Self.carol])
        try await store.sync([
            TestMessage("$bob", in: Self.room, from: PresentationStore.bob, body: "lunch at noon", at: 1_700_000_000_000),
            TestMessage("$carol", in: Self.room, from: Self.carol, body: "a secret", at: 1_700_000_010_000),
            Self.richReply("$toBob", to: "$bob", at: 1_700_000_020_000),
            Self.richReply("$toCarol", to: "$carol", at: 1_700_000_030_000),
        ])
        try await store.ignore([Self.carol])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        // Act
        await frames.run { model.statistics.applications == 1 }
        let toBob = Self.quote(of: "$toBob", in: model)
        let toCarol = Self.quote(of: "$toCarol", in: model)

        // Assert
        guard case .shown(.message(let original))? = toBob?.target else {
            Issue.record("the reply to bob quotes \(String(describing: toBob))")
            await store.release()
            return
        }
        #expect(original.header.sender == PresentationStore.bob)
        #expect(toCarol?.target == .blocked)
        await store.release()
    }

    /// A removed thread root keeps its thread: in the conversation its removal row carries the replies (the only way into
    /// them, since the conversation hides thread replies), and so does the card's root (DESIGN.md 3.9, "Root removed").
    @Test func removedRootKeepsItsRepliesInBothCards() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Root", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "where should we meet?", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
            TestMessage.redaction("$remove", of: "$root", in: Self.room, at: 1_700_000_140_000),
        ])
        let frames = TestFrames()
        let conversation = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        let thread = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .thread(root: try EventId("$root")))

        // Act
        await frames.run { conversation.statistics.applications == 1 && thread.statistics.applications == 1 }
        let row = conversation.rows.first { $0.id == .item(.event(try! EventId("$root"))) }
        let cardRoot: TimelineItem? = if case .read(let item) = thread.threadRoot { item } else { nil }
        await store.release()

        // Assert
        guard case .redacted(let header)? = row?.content, case .redacted(let cardHeader)? = cardRoot?.content else {
            Issue.record("the removed root shows as \(String(describing: row)) and \(String(describing: cardRoot))")
            return
        }
        #expect(header.thread == .root(replies: .exact(1), participation: .no))
        #expect(cardHeader.thread == .root(replies: .exact(1), participation: .no))
    }

    /// A rich reply's quote names the thread its original is a reply in, so Show Original opens the thread card at it; a
    /// quote of the root, which is in the conversation, names none (DESIGN.md 3.9).
    @Test func quoteOfAThreadReplyNamesItsThread() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Root", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$root", in: Self.room, from: PresentationStore.alice, body: "where should we meet?", at: 1_700_000_000_000),
            Self.reply("$r1", from: PresentationStore.bob, at: 1_700_000_060_000),
            Self.richReply("$toReply", to: "$r1", at: 1_700_000_070_000),
            Self.richReply("$toRoot", to: "$root", at: 1_700_000_080_000),
        ])
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)

        // Act
        await frames.run { model.statistics.applications == 1 }
        let toReply = Self.quote(of: "$toReply", in: model)
        let toRoot = Self.quote(of: "$toRoot", in: model)
        await store.release()

        // Assert
        #expect(toReply?.event == (try EventId("$r1")))
        #expect(toReply?.thread == (try EventId("$root")))
        #expect(toRoot != nil)
        #expect(toRoot?.thread == nil)
    }

    /// A reply of `sender` in the thread of `$root`.
    nonisolated static func reply(_ id: String, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"$root"}}"#,
            at: timestamp)
    }

    /// Alice's rich reply to `target`.
    nonisolated static func richReply(_ id: String, to target: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"\#(target)"}}}"#, at: timestamp)
    }

    /// The header of the thread window's root, when its read gave one.
    static func root(of model: TimelineModel) -> EventHeader? {
        guard case .read(let item?) = model.threadRoot, case .message(let message) = item.content else {
            return nil
        }
        return message.header
    }

    /// The quote of the reply row of `event` in `model`.
    static func quote(of event: String, in model: TimelineModel) -> ReplyQuote? {
        model.rows.compactMap { row -> ReplyQuote? in
            guard case .message(let message) = row.content, message.header.event.rawValue == event, case .to(let quote) = message.reply else {
                return nil
            }
            return quote
        }.first
    }
}
