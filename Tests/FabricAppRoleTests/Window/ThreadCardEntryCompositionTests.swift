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

/// What reaches the thread card from outside it, through the production composition (DESIGN.md 3.9, C54): the card
/// loads its replies' pictures as the conversation does; Show Original on a quote of a thread reply opens the card at the
/// reply instead of moving the conversation; a row of the Threads list opens the card beside the conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadCardEntryCompositionTests {
    /// The thread's root, Alice's.
    nonisolated static let root = ThreadCardCompositionTests.root
    /// The thread's reply.
    nonisolated static let reply = ThreadCardCompositionTests.reply
    /// The room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")

    /// Launches over two rooms, the first holding Alice's root and one thread reply with `content`, placed in the
    /// thread's order as the sync engine places live thread replies, then `extra`.
    static func launch(reply content: String, extra: [SceneMessage] = []) async throws -> OpenWindow {
        let thread = [
            SceneMessage.text(root.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000),
            SceneMessage(room: room, id: reply.rawValue, type: "m.room.message", content: content, timestamp: 1_700_000_200_000),
        ]
        return try await OpenWindow.launch(rooms: 2, extra: thread + extra) { scene, account in
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive([ThreadLiveReply(event: reply, root: root)], batch: batch, in: &txn)
            }
        }
    }

    /// A text reply in the thread.
    static let textReply =
        #"{"msgtype":"m.text","body":"the cafe","m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}"#

    /// A photo reply in the thread, its picture `harbour` on the homeserver.
    static let photoReply =
        #"{"msgtype":"m.image","body":"harbour.png","url":"mxc://fabric.test/harbour","info":{"mimetype":"image/png","w":400,"h":300,"size":1234},"m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}"#

    /// A photo replied in the thread loads in the card: the card asks the homeserver for its thumbnail, which the
    /// conversation, hiding thread replies, never does.
    @Test func cardLoadsThePicturesOfItsReplies() async throws {
        // Arrange
        let open = try await Self.launch(reply: Self.photoReply)
        try await open.showRoomWithRows(open.rooms[0])
        let askedBeforeTheCard = open.scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/harbour") }

        // Act
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        await open.scene.settle { open.scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/harbour") } }
        let askedByTheCard = open.scene.transport.paths.contains { $0.contains("/media/thumbnail/fabric.test/harbour") }
        await open.close()

        // Assert
        #expect(!askedBeforeTheCard)
        #expect(askedByTheCard)
    }

    /// Alice's rich reply in the conversation quotes the thread's reply, which the conversation hides: Show Original
    /// opens the thread card with the reply selected, and the conversation stays where it was, on the live end.
    @Test func showOriginalOfAThreadReplyOpensTheCardAtIt() async throws {
        // Arrange
        let quoting = SceneMessage(
            room: Self.room, id: "$quoting:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"agreed","m.relates_to":{"m.in_reply_to":{"event_id":"$reply:fabric.test"}}}"#,
            timestamp: 1_700_000_300_000)
        let open = try await Self.launch(reply: Self.textReply, extra: [quoting])
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let conversation = window.timeline.model
        let row = try ThreadCardCompositionTests.rowView(of: "$quoting:fabric.test", in: window.timeline)
        let showOriginal = try #require(row.accessibilityCustomActions()?.first { $0.name == "Show Original" })

        // Act
        await open.scene.settled { _ = showOriginal.handler?() }
        let card = window.threadCard.timeline
        await open.scene.settle { card.table.selectedRow >= 0 && card.displayed.indices.contains(card.table.selectedRow) }
        let selected = card.displayed.indices.contains(card.table.selectedRow) ? card.displayed[card.table.selectedRow].id : nil
        let opened = ThreadCardCompositionTests.cardIsOpen(open)
        let sameConversation = window.timeline.model === conversation
        let conversationFocus = window.timeline.model?.focus
        await open.close()

        // Assert
        #expect(opened)
        #expect(selected == .item(.event(Self.reply)))
        #expect(card.pendingOriginal == nil)
        #expect(sameConversation)
        #expect(conversationFocus == EventFocus.none)
    }

    /// View › Threads lists the room's thread in the Threads tab; choosing it opens the thread card beside the
    /// conversation card, whose transcript keeps the room's main timeline.
    @Test func threadsListRowOpensTheThreadCard() async throws {
        // Arrange
        let open = try await Self.launch(reply: Self.textReply)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.header.content?.conversation == open.rooms[0].rawValue }
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { list.displayed.contains { $0.id == Self.root } }
        let index = try #require(list.displayed.firstIndex { $0.id == Self.root })

        // Act
        await open.scene.settled { list.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        await open.scene.settle { window.threadCard.timeline.displayed.count >= 2 }
        let opened = ThreadCardCompositionTests.cardIsOpen(open)
        let conversationThread = window.timeline.model?.thread
        await open.close()

        // Assert
        #expect(opened)
        #expect(conversationThread == .main)
    }
}
