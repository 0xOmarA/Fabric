import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Which rows may root a thread (`threading.md` 14 to 18; R077): the classifier reads each event's cleartext
/// `m.relates_to` into its header, so a row whose event carries any `rel_type` (a thread reply, a reference, a relation
/// Fabric does not know) may root none, and a plain message or a rich reply (`m.in_reply_to` alone) may.
@MainActor
@Suite(.scratchDirectory)
struct ThreadRootingTests {
    /// The room.
    static let room = try! RoomId("!rooting:example.org")
    /// The first message's time.
    static let start: Int64 = 1_700_006_400_000

    /// The main timeline's rows: the plain message and the rich reply may root a thread, the reference and the unknown
    /// relation may not; in the thread's view the thread reply may not either.
    @Test func headerRootingFollowsTheEventsRelationType() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Rooting", members: [PresentationStore.alice])
        try await store.sync([
            TestMessage("$plain", in: Self.room, body: "plain", at: Self.start),
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"m.in_reply_to":{"event_id":"$plain"}}}"#, at: Self.start + 1),
            TestMessage(
                "$reference", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"reference","m.relates_to":{"rel_type":"m.reference","event_id":"$plain"}}"#, at: Self.start + 2),
            TestMessage(
                "$custom", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"custom","m.relates_to":{"rel_type":"org.example.custom","event_id":"$plain"}}"#,
                at: Self.start + 3),
            TestMessage(
                "$inThread", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$plain","is_falling_back":true,"m.in_reply_to":{"event_id":"$plain"}}}"#,
                at: Self.start + 4),
        ])
        let replies = [ThreadLiveReply(event: try EventId("$inThread"), root: try EventId("$plain"))]
        let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive(replies, batch: batch, in: &txn) }
        let frames = TestFrames()

        // Act
        let main = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        let thread = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .thread(root: try EventId("$plain")))
        await frames.run { main.statistics.applications == 1 && thread.statistics.applications == 1 }
        let mainRooting = Self.rooting(of: main)
        let threadRooting = Self.rooting(of: thread)
        await store.release()

        // Assert
        #expect(mainRooting["$plain"] == .mayRoot)
        #expect(mainRooting["$reply"] == .mayRoot)
        #expect(mainRooting["$reference"] == .related)
        #expect(mainRooting["$custom"] == .related)
        #expect(threadRooting["$inThread"] == .related)
    }

    /// The rooting of each message row of `model`, by event ID.
    static func rooting(of model: TimelineModel) -> [String: ThreadRooting] {
        var found: [String: ThreadRooting] = [:]
        for row in model.rows {
            if case .message(let message) = row.content {
                found[message.header.event.rawValue] = message.header.rooting
            }
        }
        return found
    }
}
