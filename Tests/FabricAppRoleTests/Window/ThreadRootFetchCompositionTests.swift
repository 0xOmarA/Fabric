import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The Threads tab's fetches of thread roots this Mac lacks, in the production window (C89, DC 8.8): the list asks the
/// lease's event loader for each root with `GET /rooms/{roomId}/event/{eventId}` in the background, so a request the
/// server holds never keeps the list from showing what sync brings, and a fetch that failed is tried again at the
/// best-effort backoff on the process's clock until the server answers, never in a flood.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadRootFetchCompositionTests {
    /// The room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The root this Mac lacks.
    nonisolated static let root = try! EventId("$root:fabric.test")
    /// Alice's reply in the thread of the missing root.
    nonisolated static let reply = try! EventId("$reply:fabric.test")
    /// The root of the second thread, which sync brings with its reply.
    nonisolated static let otherRoot = try! EventId("$other:fabric.test")
    /// The path of the missing root's fetch by ID.
    static let rootPath = "/_matrix/client/v3/rooms/!room0:fabric.test/event/$root:fabric.test"
    /// The path of the room's server thread list.
    static let threadsPath = "/_matrix/client/v1/rooms/!room0:fabric.test/threads"
    /// The sync path.
    static let syncPath = "/_matrix/client/v3/sync"

    /// The requested thread replaces an open one promptly. A 404 replaces the delayed skeleton with one reason.
    @Test func missingNotificationRootUsesTheRightCard() async throws {
        // Arrange
        let open = try await Self.launch { $0.hold(.get, Self.rootPath) }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let card = window.threadCard
        let prior = try EventId("$m0-0:fabric.test")
        window.openThread(prior, in: open.timelineKey)
        await open.scene.settle { card.content?.root == prior }
        let hadPriorThread = card.content?.root == prior

        // Act
        window.navigate(to: .event(open.account.key, open.rooms[0], Self.reply, .thread(root: Self.root)))
        await open.scene.settle { open.scene.transport.count(.get, Self.rootPath) == 1 && card.awaitsRoot }
        await open.scene.time.advance(by: .milliseconds(149))
        _ = await open.scene.rest()
        let showedEarly = Self.feedback(SkeletonView.self, in: card.view) != nil
        let usedRequestedCard = window.inspector.content == .thread(open.rooms[0], root: Self.root) && card.content == nil
        let hidRootActions = card.composer == nil && card.header.more.isHidden && window.threadRootMenu() == nil
        await open.scene.time.advance(by: .milliseconds(1))
        await open.scene.settle { Self.feedback(SkeletonView.self, in: card.view) != nil }
        let showedSkeleton = Self.feedback(SkeletonView.self, in: card.view) != nil
        open.scene.transport.answerOnce(.get, Self.rootPath, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"gone"}"#)
        await open.scene.settle { Self.feedback(InlineErrorLineView.self, in: card.view) != nil }
        let failure = Self.feedback(InlineErrorLineView.self, in: card.view)
        let keptSkeleton = Self.feedback(SkeletonView.self, in: card.view) != nil
        let conversationContinued = window.timeline.jumpStatus.isHidden
        await open.close()

        // Assert
        #expect(hadPriorThread)
        #expect(usedRequestedCard)
        #expect(hidRootActions)
        #expect(!showedEarly)
        #expect(showedSkeleton)
        #expect(failure?.sentence.stringValue == "Message not found.")
        #expect(failure?.retry == nil)
        #expect(!keptSkeleton)
        #expect(conversationContinued)
    }

    /// A temporary server failure can be retried and the requested root takes the feedback's place.
    @Test func failedNotificationRootCanBeRetried() async throws {
        // Arrange
        let open = try await Self.launch {
            $0.answer(.get, Self.rootPath, status: 500, body: #"{"errcode":"M_UNKNOWN","error":"busy"}"#)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let card = window.threadCard
        window.navigate(to: .event(open.account.key, open.rooms[0], Self.reply, .thread(root: Self.root)))
        await open.scene.settle { Self.feedback(InlineErrorLineView.self, in: card.view) != nil }
        let failure = Self.feedback(InlineErrorLineView.self, in: card.view)
        let sentence = failure?.sentence.stringValue

        // Act
        open.scene.transport.answer(.get, Self.rootPath, status: 200, body: Self.rootJSON)
        failure?.retry?.performClick(nil)
        _ = await open.scene.rest()
        await open.scene.time.advance(by: .seconds(8))
        await open.scene.settle { card.content?.root == Self.root }
        let shownRoot = card.content?.root
        let remainingFailure = Self.feedback(InlineErrorLineView.self, in: card.view)
        let showsActions = !card.header.more.isHidden && card.composer != nil
        await open.close()

        // Assert
        #expect(sentence == "Message can't be loaded right now.")
        #expect(failure?.retry != nil)
        #expect(shownRoot == Self.root)
        #expect(remainingFailure == nil)
        #expect(showsActions)
    }

    /// Finds feedback inside the production thread card's body.
    private static func feedback<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        (view as? View) ?? view.subviews.lazy.compactMap { feedback(type, in: $0) }.first
    }

    /// The server holds the fetch of the missing root unanswered. A later `/sync` brings a second thread, root and
    /// reply: the list shows it while the root's request is still held, the missing root still waiting, and the root
    /// was asked for once.
    @Test func aHeldRootFetchDoesNotHoldBackTheNextThread() async throws {
        // Arrange
        let open = try await Self.launch { transport in
            transport.hold(.get, Self.rootPath)
        }
        let list = try await Self.showThreadsTab(open)
        await open.scene.settle { open.scene.transport.count(.get, Self.rootPath) == 1 }

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.otherThreadSync)
        await open.scene.settle { list.displayed.contains { $0.id == Self.otherRoot && Self.isShown($0.root) } }
        let listed = list.displayed.map(\.id)
        let waiting = list.displayed.first { $0.id == Self.root }?.root
        let requests = open.scene.transport.count(.get, Self.rootPath)
        await open.close()

        // Assert
        #expect(listed == [Self.otherRoot, Self.root])
        #expect(waiting == .missing(.fetching))
        #expect(requests == 1)
    }

    /// The fetch of the missing root fails (503). The list does not leave it missing for good: once the best-effort
    /// backoff has passed on the process's clock it asks again, the server now answers, and the root's text shows,
    /// after a handful of requests, never a flood. Before the fix the failed fetch's commit brought one more read whose
    /// fetch the loader answered from its retry instant, without a request or a commit, and nothing ever asked again.
    @Test func aFailedRootFetchIsTriedAgainAtTheBackoff() async throws {
        // Arrange
        let open = try await Self.launch { transport in
            transport.answer(.get, Self.rootPath, status: 503, body: #"{"errcode":"M_UNKNOWN","error":"busy"}"#)
        }
        let list = try await Self.showThreadsTab(open)
        await open.scene.settle { open.scene.transport.count(.get, Self.rootPath) >= 1 }
        _ = await open.scene.rest()
        let whileFailing = list.displayed.first?.root
        let failedRequests = open.scene.transport.count(.get, Self.rootPath)

        // Act
        open.scene.transport.answer(.get, Self.rootPath, status: 200, body: Self.rootJSON)
        var advanced = 0
        while !(list.displayed.first.map { Self.isShown($0.root) } ?? false), advanced < 8 {
            await open.scene.time.advance(by: .seconds(2))
            _ = await open.scene.rest()
            advanced += 1
        }
        let shown = list.displayed.first
        let text = shown.map { list.text(of: $0) }
        let requests = open.scene.transport.count(.get, Self.rootPath)
        await open.close()

        // Assert
        #expect(whileFailing == .missing(.unavailable))
        #expect(shown?.id == Self.root)
        #expect(text?.hasPrefix("where should we meet?") == true)
        #expect(requests > failedRequests)
        #expect(requests <= failedRequests + 3, "\(requests) requests after \(failedRequests) failed ones")
    }

    /// Whether `root` shows the root's message rather than a placeholder.
    static func isShown(_ root: ReferencedEvent) -> Bool {
        if case .shown = root { true } else { false }
    }

    /// Launches over one room holding Alice's reply in a thread whose root the store lacks, the server's thread list
    /// empty and `script` applied to the wire.
    static func launch(_ script: @escaping (HeldTransport) -> Void) async throws -> OpenWindow {
        let replyMessage = SceneMessage(room: room, id: reply.rawValue, type: "m.room.message", content: threadReply("the cafe", to: root), timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [replyMessage]) { scene, _ in
            scene.transport.answer(.get, Self.threadsPath, status: 200, body: #"{"chunk":[]}"#)
            script(scene.transport)
        }
        await open.waitUntilOwned()
        return open
    }

    /// Shows the room and opens its Threads tab; returns once the list shows the thread of the missing root.
    static func showThreadsTab(_ open: OpenWindow) async throws -> ThreadListViewController {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { list.displayed.contains { $0.id == root } }
        return list
    }

    /// A text reply saying `body` in the thread of `root`.
    static func threadReply(_ body: String, to root: EventId) -> String {
        #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#
    }

    /// The missing root as the server answers its fetch by ID.
    static let rootJSON =
        #"{"event_id":"$root:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"where should we meet?"}}"#

    /// A `/sync` that brings a second thread to the room, its root and a reply newer than the first thread's.
    static let otherThreadSync = #"""
        {"next_batch":"s-other","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#
        {"event_id":"$other:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000300000,"content":{"msgtype":"m.text","body":"lunch?"}},\#
        {"event_id":"$other-reply:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000400000,"content":\#
        {"msgtype":"m.text","body":"noon","m.relates_to":{"rel_type":"m.thread","event_id":"$other:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$other:fabric.test"}}}}\#
        ],"limited":false}}}}}
        """#
}
