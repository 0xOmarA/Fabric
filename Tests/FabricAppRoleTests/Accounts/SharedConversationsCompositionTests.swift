import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNet
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Observation
import Testing

/// Shared Conversations through the production composition (R091; ES 1.8.1, `mutual_rooms.md`): the shown account's
/// session vends a `MutualRoomsModel` over the account's store and its directory reader, which asks the scripted
/// homeserver's `GET /mutual_rooms` with the account's credential once the server's `/versions` lists v1.19.
///
/// No wait has a clock: each test settles the scene, woken by the model's observed changes, until no server page is on
/// its way, and fails when the scene comes to rest first.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SharedConversationsCompositionTests {
    /// The path of the list.
    nonisolated static let path = "/_matrix/client/v1/mutual_rooms"
    /// A room only the server lists.
    nonisolated static let remote = try! RoomId("!b:fabric.test")
    /// The room summary shared with room previews.
    nonisolated static let summary = "/_matrix/client/v1/room_summary/!b:fabric.test"

    /// The profile prefetches before the disclosure is pressed, and a new page keeps the current room's focus.
    @Test func profilePrefetchAndSummaryKeepTheFocusedRoom() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.19"]}"#)
            scene.transport.hold(.get, Self.path)
            scene.transport.hold(.get, Self.summary)
        }
        await open.waitUntilOwned()
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.scene.settle {
            open.scene.transport.count(.get, Self.path) == 1 && open.window.details.panel?.body.cardViews.flatMap(\.rowViews).contains {
                $0.rowCommand == .sharedConversations && $0.detail?.stringValue == "1"
            } == true
        }
        let panel = try #require(open.window.details.panel)
        let shared = { panel.body.cardViews.flatMap(\.rowViews).first { $0.rowCommand == .sharedConversations } }
        let prefetched = panel.pages.isEmpty
        let localCount = shared()?.detail?.stringValue
        open.scene.transport.answerOnce(.get, Self.path, status: 200, body: #"{"joined":["!room0:fabric.test"],"count":2,"next_batch":"more"}"#)
        await open.scene.settle { shared()?.detail?.stringValue == "2" }
        _ = shared()?.accessibilityPerformPress()
        await open.scene.settle { !panel.pages.isEmpty }
        let page = try #require(panel.pages.last?.cards)
        let local = DetailsCommand.openConversation(open.rooms[0])
        await open.scene.settle { page.cardViews.first?.rowViews.contains { $0.rowCommand == local } == true }
        let first = try #require(page.cardViews.first?.rowViews.first { $0.rowCommand == local })
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let focused = window.makeFirstResponder(first)

        // Act
        open.scene.transport.answerOnce(.get, Self.path, status: 200, body: #"{"joined":["!b:fabric.test"],"count":2}"#)
        let more = page.cardViews.first?.rowViews.first { row in
            if case .link(_, .showMore) = row.row { return true }
            return false
        }?.link
        more?.performClick(nil)
        await open.scene.settle { open.scene.transport.count(.get, Self.summary) == 1 }
        let pending = page.cardViews.first?.rowViews.last
        let showedSkeleton = pending?.subviews.contains { $0 is SkeletonView } == true
        let hidPendingAction = pending?.rowCommand == nil
        open.scene.transport.answerOnce(.get, Self.summary, status: 200, body:
            #"{"room_id":"!b:fabric.test","name":"Elsewhere","num_joined_members":3,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#)
        await open.scene.settle { page.cardViews.first?.rowViews.last?.title.stringValue == "Elsewhere" }
        let resolved = page.cardViews.first?.rowViews.last
        let retained = page.cardViews.first?.rowViews.first === first
        let retainedFocus = window.firstResponder === first
        let requests = open.scene.transport.requests(.get, Self.path)
        await open.close()

        // Assert
        #expect(prefetched && localCount == "1")
        #expect(focused && retained && retainedFocus)
        #expect(showedSkeleton && hidPendingAction)
        #expect(resolved?.rowCommand == .openConversation(Self.remote))
        #expect(resolved?.title.stringValue == "Elsewhere")
        #expect(requests.count == 2 && requests.last?.query("from") == "more")
    }

    /// The store shows the account and Alice joined to `!room0`; the server lists `!room0` and `!b`, count 2, no next
    /// batch: the model shows `!room0` known to both and `!b` known to the server, with one request carrying Alice's ID
    /// and the account's token.
    @Test func sharedConversationsComeFromTheStoreAndTheServerThroughTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.18","v1.19"]}"#)
            scene.transport.answer(.get, Self.path, status: 200, body: #"{"joined":["!room0:fabric.test","!b:fabric.test"],"count":2}"#)
        }
        await open.waitUntilOwned()
        let model = open.session.makeMutualRooms(with: AppScene.alice)

        // Act
        model.load()
        let list = await Self.settled(model, in: open)
        let requests = open.scene.transport.requests(.get, Self.path)
        await open.close()

        // Assert
        #expect(list?.rooms == [MutualRoom(room: open.rooms[0], source: .both), MutualRoom(room: Self.remote, source: .server)])
        #expect(list?.count == 2)
        #expect(requests.count == 1)
        #expect(requests.first?.query("user_id") == AppScene.alice.rawValue)
        #expect(requests.first?.authorization == .bearer(AppScene.accessToken))
    }

    /// The server refuses the list with `M_UNRECOGNIZED` 404: `!room0` stays listed from the store, and the server's part
    /// reads unavailable, so the page says the server did not list them.
    @Test func sharedConversationsKeepTheLocalListWhenTheServerRefuses() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.19"]}"#)
            scene.transport.answer(.get, Self.path, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        }
        await open.waitUntilOwned()
        let model = open.session.makeMutualRooms(with: AppScene.alice)

        // Act
        model.load()
        let list = await Self.settled(model, in: open)
        let requests = open.scene.transport.count(.get, Self.path)
        await open.close()

        // Assert
        #expect(list?.rooms == [MutualRoom(room: open.rooms[0], source: .local)])
        #expect(list?.caption == .serverDidNotList)
        #expect(requests == 1)
        guard case .unavailable = list?.server else {
            Issue.record("the server's part is not marked unavailable: \(String(describing: list?.server))")
            return
        }
    }

    /// The list once no server page is on its way, settling `open`'s scene until it is (the model's observed changes
    /// wake the wait); nil, with the issue recorded, when the scene comes to rest first.
    static func settled(_ model: MutualRoomsModel, in open: OpenWindow) async -> MutualRoomsList? {
        await open.scene.settle { finished(model) != nil }
        return finished(model)
    }

    /// The list `model` shows once no server page is on its way; nil before.
    static func finished(_ model: MutualRoomsModel) -> MutualRoomsList? {
        guard case .shown(let list) = model.state else {
            return nil
        }
        switch list.server {
        case .loading: return nil
        case .complete, .more, .unavailable, .notServed: return list
        }
    }
}
