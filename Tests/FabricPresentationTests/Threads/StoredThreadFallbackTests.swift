import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The event a thread message falls back to, read from the store (`threading.md` 98 to 100; R086): the newest message
/// or sticker of the thread that another client very likely shows, never a reaction, an edit or a redacted message, and
/// the root when the thread holds nothing else.
@Suite(.scratchDirectory)
struct StoredThreadFallbackTests {
    /// The room.
    static let room = try! RoomId("!fallback:example.org")
    /// The thread's root.
    static let root = try! EventId("$root")
    /// The first message's time.
    static let start: Int64 = 1_700_006_400_000

    /// A thread of messages A and B, then a reaction to B, a redacted message and an edit of A: the fallback names B.
    @Test func latestChoiceSkipsReactionsEditsAndRedactedMessages() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Fallback", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "root", at: Self.start),
            Self.threadMessage("$a", at: Self.start + 1),
            Self.threadMessage("$b", at: Self.start + 2),
            .reaction("$like", to: "$b", key: "👍", in: Self.room, from: PresentationStore.alice, at: Self.start + 3),
            Self.threadMessage("$gone", at: Self.start + 4),
            TestMessage(
                "$fix", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"* fixed","m.new_content":{"msgtype":"m.text","body":"fixed"},"m.relates_to":{"rel_type":"m.replace","event_id":"$a"}}"#,
                at: Self.start + 5),
            .redaction("$redaction", of: "$gone", in: Self.room, at: Self.start + 6),
        ])
        try await Self.place(["$a", "$b", "$like", "$gone", "$fix"], in: store)

        // Act
        let target = await StoredThreadFallback(readers: store.readers).target(inThreadOf: Self.root, in: Self.room)
        await store.release()

        // Assert
        #expect(target == .latest(try EventId("$b")))
    }

    /// A thread whose only event after the root is a reaction falls back to the root, as does a root with no thread.
    @Test func threadWithoutAnotherMessageFallsBackToTheRoot() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Fallback", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$root", in: Self.room, body: "root", at: Self.start),
            .reaction("$like", to: "$root", key: "👍", in: Self.room, from: PresentationStore.alice, at: Self.start + 1),
        ])
        try await Self.place(["$like"], in: store)

        // Act
        let reactionOnly = await StoredThreadFallback(readers: store.readers).target(inThreadOf: Self.root, in: Self.room)
        let noThread = await StoredThreadFallback(readers: store.readers).target(inThreadOf: try EventId("$nothing"), in: Self.room)
        await store.release()

        // Assert
        #expect(reactionOnly == .root)
        #expect(noThread == .root)
    }

    /// A thread message of Alice's with `id`.
    static func threadMessage(_ id: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"\#(id)","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
            at: timestamp)
    }

    /// Appends `events` to the thread's order in this order, as the sync merge does.
    static func place(_ events: [String], in store: PresentationStore) async throws {
        let replies = try events.map { ThreadLiveReply(event: try EventId($0), root: root) }
        let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive(replies, batch: batch, in: &txn) }
    }
}
