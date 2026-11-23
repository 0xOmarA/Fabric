import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Threads tab keeps its cards' text in one bucket of the window's text caches, which keep five timelines' lines
/// (`.build/reviews/text-cache-writers-1122.md`): a tab of eight threads, kept per thread, pushed the shown
/// conversation's typeset text out in one pass, and its own first cards' with it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabTextBucketTests {
    /// The conversation the threads are in.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The number of threads, more than the five timelines whose lines the cache keeps.
    static let threads = 8

    /// Fails if showing a Threads tab of eight threads pushes the conversation's typeset text out of the cache, or if
    /// a card is left without its text.
    @Test func aTabOfEightThreadsKeepsTheConversationsTextAndEveryCardsText() async throws {
        // Arrange
        let roots = try (0..<Self.threads).map { try EventId("$root\($0):fabric.test") }
        let replies = try (0..<Self.threads).map { try EventId("$reply\($0):fabric.test") }
        var messages: [SceneMessage] = []
        for index in 0..<Self.threads {
            let at = Int64(1_700_000_100_000 + index * 1_000)
            messages.append(SceneMessage.text(roots[index].rawValue, in: Self.room, body: "topic number \(index)", at: at))
            messages.append(SceneMessage(
                room: Self.room, id: replies[index].rawValue, type: "m.room.message", content: Self.reply("answer \(index)", to: roots[index]),
                timestamp: at + 500))
        }
        let open = try await OpenWindow.launch(rooms: 2, extra: messages) { scene, account in
            let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(
                    zip(replies, roots).map { ThreadLiveReply(event: $0, root: $1) }, batch: batch, in: &txn)
            }
        }
        let window = open.window
        try await open.showRoomWithRows(Self.room)
        await open.scene.settle { window.shownFacts?.room == Self.room }
        let width = try #require(window.timeline.layoutWidth)
        let shown = try #require(window.timeline.displayed.last { if case .message = $0.content { true } else { false } })
        let conversation = TimelineKey(account: open.account.key, room: Self.room, thread: .main)
        let typesetBefore = window.textLayout.preparedText(of: shown, in: conversation, width: width) != nil

        // Act
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { Set(list.displayed.map(\.id)) == Set(roots) }
        _ = await open.scene.rest()
        let typesetAfter = window.textLayout.preparedText(of: shown, in: conversation, width: width) != nil
        let cardsWithoutText = list.rowsWithoutText
        await open.close()

        // Assert
        #expect(typesetBefore)
        #expect(typesetAfter, "the Threads tab pushed the shown conversation's lines out")
        #expect(cardsWithoutText == 0)
    }

    /// A thread reply's content: `body`, in the thread of `root`.
    static func reply(_ body: String, to root: EventId) -> String {
        #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#
    }
}
