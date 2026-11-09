import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Other users' read receipts projected onto one message for the Seen by row of its More actions menu (owner
/// 2026-11-08; spec `receipts.md`): who counts, in which order, with which names and times.
@MainActor
@Suite(.scratchDirectory)
struct MessageReadersTests {
    /// A group room.
    static let group = try! RoomId("!group:example.org")
    /// Carol, a third member.
    static let carol = try! UserId("@carol:example.org")

    /// On Alice's message, Bob's receipt at the message and Carol's at a later one both count, the newer receipt first,
    /// each with their name and receipt time; Alice's own receipt at an earlier message does not reach it.
    @Test func receiptsAtOrAfterTheMessageCountNewestFirst() async throws {
        // Arrange
        let store = try await Self.group(messages: [
            TestMessage("$first", in: Self.group, body: "first", at: 1_700_000_100_000),
            TestMessage("$theirs", in: Self.group, body: "theirs", at: 1_700_000_101_000),
            TestMessage("$later", in: Self.group, from: Self.carol, body: "later", at: 1_700_000_102_000),
        ])
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$theirs", readAt: 1_700_000_200_000)
        try await store.receipt(Self.group, from: Self.carol, at: "$later", readAt: 1_700_000_300_000)
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$first", readAt: 1_700_000_400_000)

        // Act
        let seen = await Self.readers(of: "$theirs", in: store)

        // Assert
        #expect(seen.users == [Self.carol, PresentationStore.bob])
        #expect(seen.readers?.map(\.name) == [.named(UserText("Carol")), .named(UserText("Bob"))])
        #expect(seen.readers?.map(\.reader.readAt) == [ServerInstant(milliseconds: 1_700_000_300_000), ServerInstant(milliseconds: 1_700_000_200_000)])
        await store.release()
    }

    /// The account's own receipt and an ignored user's never count, nor does Alice's private receipt (only the account's
    /// own is ever shared, so no other user's counts); Carol's public one does. A message nobody has read lists nobody.
    @Test func ownIgnoredAndPrivateReceiptsNeverCount() async throws {
        // Arrange
        let store = try await Self.group(messages: [
            TestMessage("$own", in: Self.group, from: PresentationStore.me, body: "mine", at: 1_700_000_101_000),
            TestMessage("$unread", in: Self.group, from: PresentationStore.me, body: "unread", at: 1_700_000_102_000),
        ])
        try await store.receipt(Self.group, from: PresentationStore.me, at: "$own")
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$own")
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$own", type: "m.read.private")
        try await store.receipt(Self.group, from: Self.carol, at: "$own")
        try await store.ignore([PresentationStore.bob])

        // Act
        let own = await Self.readers(of: "$own", in: store)
        let unread = await Self.readers(of: "$unread", in: store)

        // Assert
        #expect(own.users == [Self.carol])
        #expect(unread == .readers([]))
        await store.release()
    }

    /// A message the room's live sequence does not hold cannot say who read it, so its Seen by row is left out.
    @Test func messageNotInTheLiveSequenceCannotSay() async throws {
        // Arrange
        let store = try await Self.group(messages: [TestMessage("$m1", in: Self.group, body: "first", at: 1_700_000_100_000)])
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$m1")

        // Act
        let missing = await Self.readers(of: "$elsewhere", in: store)

        // Assert
        #expect(missing == .unknown)
        await store.release()
    }

    /// A thread reply the room's live sequence does not hold (the thread's own pagination loaded it) is placed by the
    /// thread's order: Bob's receipt of the thread at the later reply and Carol's unthreaded one at the first reply count
    /// for the first, newest first, and only Bob's for the later one; Alice's `main` receipt never marks a thread reply
    /// read. The main timeline, which does not hold the replies, still cannot say.
    @Test func threadOnlyReplyIsPlacedByTheThreadsOrder() async throws {
        // Arrange
        let store = try await Self.group(messages: [TestMessage("$root", in: Self.group, body: "shall we meet?", at: 1_700_000_100_000)])
        try await store.island(
            [Self.threadReply("$r1", at: 1_700_000_101_000), Self.threadReply("$r2", at: 1_700_000_102_000)], in: Self.group, focus: "$r1", start: "t0",
            end: "t1")
        try await ServerNoticeThreadTests.append(["$r1", "$r2"], toThreadOf: "$root", in: Self.group, store: store)
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$r2", thread: "$root", readAt: 1_700_000_300_000)
        try await store.receipt(Self.group, from: Self.carol, at: "$r1", readAt: 1_700_000_200_000)
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$r2", thread: "main", readAt: 1_700_000_400_000)
        let reading = MessageReadersReading(room: Self.group, thread: .thread(root: try EventId("$root")), account: PresentationStore.me, readers: store.readers)

        // Act
        let first = await reading.readers(of: try EventId("$r1"))
        let later = await reading.readers(of: try EventId("$r2"))
        let main = await Self.readers(of: "$r1", in: store)

        // Assert
        #expect(first.users == [PresentationStore.bob, Self.carol])
        #expect(later.users == [PresentationStore.bob])
        #expect(main == .unknown)
        await store.release()
    }

    /// On a server without threaded receipts every receipt is unthreaded and usually sits on the newest main message.
    /// A thread reply only the thread's pagination loaded has no place in the main timeline, so such a receipt is
    /// compared by when its event was sent: Carol's on a main message sent after the reply counts, Bob's on one sent
    /// before it does not, and Alice's `main` receipt on the later message never marks a thread reply read.
    @Test func unthreadedReceiptOnALaterMainMessageCountsForAThreadOnlyReply() async throws {
        // Arrange
        let store = try await Self.group(messages: [
            TestMessage("$root", in: Self.group, body: "shall we meet?", at: 1_700_000_100_000),
            TestMessage("$before", in: Self.group, from: Self.carol, body: "before", at: 1_700_000_100_500),
        ])
        try await store.island([Self.threadReply("$r1", at: 1_700_000_101_000)], in: Self.group, focus: "$r1", start: "t0", end: "t1")
        try await ServerNoticeThreadTests.append(["$r1"], toThreadOf: "$root", in: Self.group, store: store)
        try await store.sync([TestMessage("$m9", in: Self.group, from: Self.carol, body: "later", at: 1_700_000_109_000)])
        try await store.receipt(Self.group, from: Self.carol, at: "$m9", readAt: 1_700_000_200_000)
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$before", readAt: 1_700_000_300_000)
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$m9", thread: "main", readAt: 1_700_000_400_000)
        let reading = MessageReadersReading(room: Self.group, thread: .thread(root: try EventId("$root")), account: PresentationStore.me, readers: store.readers)

        // Act
        let reply = await reading.readers(of: try EventId("$r1"))

        // Assert
        #expect(reply.users == [Self.carol])
        await store.release()
    }

    /// A reply of Alice in the thread of `$root`.
    static func threadReply(_ id: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: group, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"\#(id)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }

    /// A group room (the account, Alice, Bob and Carol) holding `messages`.
    static func group(messages: [TestMessage]) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(Self.group, name: "Group", members: [PresentationStore.alice, PresentationStore.bob, Self.carol])
        try await store.sync(messages)
        return store
    }

    /// Who has read `event` of the group room's main timeline, read now.
    static func readers(of event: String, in store: PresentationStore) async -> SeenBy {
        let reading = MessageReadersReading(room: Self.group, thread: .main, account: PresentationStore.me, readers: store.readers)
        return await reading.readers(of: try! EventId(event))
    }
}

extension SeenBy {
    /// The readers, in order; nil when it cannot say.
    fileprivate var readers: [NamedReader]? {
        guard case .readers(let readers) = self else {
            return nil
        }
        return readers
    }

    /// The readers' users, in order; nil when it cannot say.
    fileprivate var users: [UserId]? {
        readers?.map(\.reader.user)
    }
}
