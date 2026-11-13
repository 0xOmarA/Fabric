import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// "Search older messages on the server" composed into the production window (DC 7.5, 14.9; ES 1.8.11; SEARCH-08):
/// Edit › Search All Rooms builds its pane over the shown account's lease, so the server button reaches the runtime's
/// `AccountServerSearch` through the app's `LeaseServerSearch` (`AccountSurface.serverSearch`), whose one
/// `POST /search` page is stored as an island the index takes in; the result is listed labelled as the server's and
/// opens from the store, its island shown in the timeline, with no `/context` request (DC 7.5: the event-focused
/// window serves an event placed in any sequence and asks `/context` only for one the store lacks). A pane built without a server side, or a lease search that never
/// reaches the runtime, fails this test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerSearchCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of the server search, as the wire sees it.
    static let searchPath = "/_matrix/client/v3/search"
    /// The message the store holds, below a gap.
    static let newer = try! EventId("$new:fabric.test")
    /// The older message only the server holds.
    static let older = try! EventId("$old:fabric.test")

    /// The store holds only the newest "budget" message of a room, below a gap, and the app owns the account:
    /// searching all rooms offers the server, pressing the button sends exactly one `POST /search`, the older message
    /// the server returned is listed after the local one labelled as the server's, and opening it shows its row with no
    /// `/context` request.
    @Test func serverButtonOfAnOwnedAccountListsTheOlderMessageAndOpensItWithoutAContextRequest() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "budget review", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.searchAnswer)
        }
        await open.waitUntilOwned()
        let pane = try #require(open.window.search)
        await open.scene.settled { pane.search(for: "budget") }
        await open.scene.settle { pane.results.displayed.count == 1 && pane.results.statusText == nil }
        let offer = pane.results.serverOffer
        let localOnly = pane.results.displayed.map(\.hit.event)

        // Act
        pane.results.serverButton.performClick(nil)
        await open.scene.settle { pane.results.displayed.count == 2 || Self.serverStopped(pane.model.state) }
        let listed = pane.results.displayed.map(\.hit.event)
        let sources = pane.results.displayed.map(\.source)
        let detail = pane.results.displayed.last?.detail
        pane.results.choose(Self.older)
        await open.scene.settle { open.scene.milestones.milestones.contains(.eventShown(room: Self.room, event: Self.older)) }
        let rest = await open.scene.rest()
        let searches = open.scene.transport.count(.post, Self.searchPath)
        let contextRequests = open.scene.transport.paths.filter { $0.contains("/context/") }.count
        let shownRoom = open.session.shownRoom
        await open.close()

        // Assert
        #expect(offer == .enabled)
        #expect(localOnly == [Self.newer])
        #expect(rest == .resting)
        #expect(searches == 1)
        #expect(listed == [Self.newer, Self.older])
        #expect(sources == [.local, .server])
        #expect(detail == "on server")
        #expect(shownRoom == Self.room)
        #expect(contextRequests == 0)
    }

    /// VoiceOver reads the server row by its button's title, and its press on the row searches the server as the
    /// button does (DESIGN.md 3.32.8: a row that shows is reachable and does what it reads as): one `POST /search`, and
    /// the older message is listed after the local one.
    @Test func voiceOverPressOnTheServerRowSearchesTheServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "budget review", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.searchAnswer)
        }
        await open.waitUntilOwned()
        let pane = try #require(open.window.search)
        await open.scene.settled { pane.search(for: "budget") }
        await open.scene.settle { pane.results.displayed.count == 1 && pane.results.statusText == nil && !pane.results.serverButton.isHidden }
        let row = pane.results.serverRow
        let read = (element: row.pressTarget.isAccessibilityElement(), role: row.pressTarget.accessibilityRole(), label: row.pressTarget.accessibilityLabel())

        // Act
        let pressed = row.pressTarget.accessibilityPerformPress()
        await open.scene.settle { pane.results.displayed.count == 2 || Self.serverStopped(pane.model.state) || !pressed }
        let listed = pane.results.displayed.map(\.hit.event)
        let searches = open.scene.transport.count(.post, Self.searchPath)
        await open.close()

        // Assert
        #expect(read.element && read.role == .button && read.label == pane.results.serverButton.title, "\(read)")
        #expect(!row.isAccessibilityElement() && row.accessibilityLabel() == nil)
        #expect(pressed)
        #expect(searches == 1)
        #expect(listed == [Self.newer, Self.older])
    }

    /// Whether `state`'s server search can no longer list anything: never offered (a pane without a server side) or its
    /// page failed.
    static func serverStopped(_ state: SearchState) -> Bool {
        guard case .results(let results) = state else {
            return false
        }
        switch results.server {
        case .notOffered, .failed, .unsupported: return true
        case .offered, .searching, .more, .finished: return false
        }
    }

    /// The server's one page: the older message, with Alice's message before it as context, bounded by tokens, and no
    /// further page.
    static let searchAnswer = #"""
        {"search_categories":{"room_events":{"count":1,"results":[{"rank":1.0,\#
        "result":{"event_id":"$old:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"budget plan"}},\#
        "context":{"start":"t-before","end":"t-after","events_before":[{"event_id":"$before:fabric.test","room_id":"!room0:fabric.test",\#
        "type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000090000,"content":{"msgtype":"m.text","body":"agenda"}}],\#
        "events_after":[]}}]}}}
        """#
}
