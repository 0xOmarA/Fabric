import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricNet
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Threads tab composed into the production window (DC 8.5, 9.6; ES 1.8.2; threads_list.yaml): View › Threads
/// builds `ThreadListModel` over the shown account's `LeaseThreads` (`AccountSurface.threads`), which asks the lease's
/// `ThreadLoader` (`AccountRuntime.threadLoader`) for `GET /_matrix/client/v1/rooms/{roomId}/threads?include=all`
/// with the account's credential; the page commits through the lease's writer and the panel's rows, read from the
/// store, show its root. A panel built over any other history, or a lease that never reaches the runtime's loader,
/// fails this test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadListCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of the room's thread list, as the wire sees it.
    static let threadsPath = "/_matrix/client/v1/rooms/!room0:fabric.test/threads"
    /// Alice's thread root, which only the server's thread list holds.
    static let root = try! EventId("$root:fabric.test")
    /// Alice's reply in the thread, bundled in the root's summary.
    static let reply = try! EventId("$reply:fabric.test")

    /// The store holds no thread of the room, the server's thread list holds Alice's and this process owns the account:
    /// opening View › Threads sends one thread-list request for all threads with the account's credential, and the
    /// panel lists Alice's root, its text shown, with one reply. The panel opens only once the account is owned: before
    /// that the lease answers `notOwned` by design (the panel asks again the next time it opens), so the answer would
    /// depend on how fast the launch acquires the lease.
    @Test func threadsPanelAsksTheServerThroughTheLeaseAndListsTheScriptedRoot() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.threadsPath, status: 200, body: Self.threadsAnswer)
        }
        await open.waitUntilOwned()
        open.session.open(Self.room, origin: .keyboard)
        await open.scene.settle { open.window.header.content?.conversation == Self.room.rawValue }

        // Act
        open.window.perform(.threads)
        let threads = open.window.threadsTab
        await open.scene.settle {
            threads?.displayed.count == 1 || Self.cannotList(threads?.model?.fetch, requests: open.scene.transport.count(.get, Self.threadsPath))
        }
        let requests = open.scene.transport.requests(.get, Self.threadsPath)
        let fetch = threads?.model?.fetch
        let listed = threads?.displayed.map(\.id)
        let replies = threads?.displayed.first?.replies
        let latest = threads?.displayed.first?.latest
        let text = threads.flatMap { list in list.displayed.first.map { list.text(of: $0) } }
        await open.close()

        // Assert
        #expect(requests.count == 1)
        #expect(requests.first?.query("include") == "all")
        #expect(requests.first?.authorization == .bearer(AppScene.accessToken))
        #expect(fetch == .complete(pages: 1))
        #expect(listed == [Self.root])
        #expect(replies == .exact(1))
        #expect(latest == Self.reply)
        #expect(text?.hasPrefix("where should we meet?") == true)
    }

    /// Whether the panel will never list the server's root, given its fetch and the number of thread-list `requests`
    /// the wire saw: no panel is shown (`fetch` is `nil`), its fetch ended without a page (the request failed, or the
    /// lease answered `notOwned` although the account is owned), or it ended with no request sent (a history other
    /// than the lease's). A fetch that sent its request and stored its page is not decided here: its rows follow from
    /// the store.
    static func cannotList(_ fetch: ThreadFetch?, requests: Int) -> Bool {
        switch fetch {
        case .stopped?: true
        case .complete?: requests == 0
        case nil: true
        case .fetching?: false
        }
    }

    /// The server's one page: Alice's root with her reply bundled in its thread summary, and no further page.
    static let threadsAnswer = #"""
        {"chunk":[{"event_id":"$root:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"where should we meet?"},\#
        "unsigned":{"m.relations":{"m.thread":{"count":1,"current_user_participated":false,"latest_event":{"event_id":"$reply:fabric.test",\#
        "room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000200000,\#
        "content":{"msgtype":"m.text","body":"the cafe","m.relates_to":{"rel_type":"m.thread","event_id":"$root:fabric.test","is_falling_back":true}}}}}}}]}
        """#
}
