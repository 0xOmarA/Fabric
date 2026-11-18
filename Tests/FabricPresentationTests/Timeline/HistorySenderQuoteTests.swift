import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A reply quotes its target's sender by the name their rows carry (owner report R14: a person known only from older
/// history showed as their Matrix ID in their messages and in the replies to them): through the shared reader, the
/// member event stored for display names a sender the room's members do not hold.
@MainActor
@Suite(.scratchDirectory)
struct HistorySenderQuoteTests {
    /// The room.
    nonisolated static let room = try! RoomId("!quotes:example.org")
    /// A person known only from a page of older history.
    nonisolated static let dana = try! UserId("@dana:example.org")

    /// Dana's member event came with an older page only; Alice replies to Dana's message: the quote reads "Dana Scully",
    /// as Dana's own row does.
    @Test func aReplyQuotesASenderKnownOnlyFromHistoryByName() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Quotes", members: [PresentationStore.alice])
        try await store.write { txn throws(StoreFailure) in
            let nid = try txn.intern(Self.room)
            try txn.execute(
                QuoteSeenProfileWrite.insert, Parameters(nid, try txn.intern(Self.dana), Array(#"{"membership":"join","displayname":"Dana Scully"}"#.utf8)),
                effect: .changes([.membership: [.room(Self.room)]]))
        }
        try await store.sync([
            TestMessage("$target", in: Self.room, from: Self.dana, body: "the files are in", at: 1_700_000_100_000),
            TestMessage(
                "$reply", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"thanks","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#, at: 1_700_000_200_000),
        ])
        let frames = TestFrames()

        // Act
        let timeline = TimelineModel(context: store.timelineContext(frames: frames, events: RecordingFetches()), room: Self.room, thread: .main)
        await frames.run { timeline.statistics.applications == 1 }
        let quote = ReplyQuoteTests.quote(in: timeline)
        await store.release()

        // Assert
        guard case .shown(.message(let quoted))? = quote?.target else {
            Issue.record("the reply quotes no shown message: \(String(describing: quote?.target))")
            return
        }
        #expect(quoted.header.senderLabel == .named(UserText("Dana Scully")))
    }
}

/// Writes a member event stored for display, as a page's settlement does.
private enum QuoteSeenProfileWrite: StoreStatement {
    /// The row.
    case insert

    /// Room, person, content.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        VALUES (?1, ?2, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
