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

/// An account's older-history service stores a server result as an island. The window's normal results page can
/// then list and open it from that island without another context request (DC 7.5, 14.9; ES 1.8.11; SEARCH-08).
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

    /// The service uses the account lease for one server page. Once stored, the page can open the older message
    /// through the result card's accessible action. Fails if either the runtime search or the preview fetches it again.
    @Test func anOlderServerResultOpensFromTheWindowWithoutAContextRequest() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "budget review", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.searchAnswer)
        }
        await open.waitUntilOwned()
        let service = try await ServerSearchListingCompositionTests.searchModel(of: open, for: "budget")
        await ServerSearchListingCompositionTests.untilResults(of: service, in: open) { _ in true }
        let offer = ServerSearchListingCompositionTests.results(of: service)?.server
        let local = ServerSearchListingCompositionTests.events(of: service)
        let search = try #require(open.window.search)

        // Act
        await open.scene.settled { service.searchServer() }
        await ServerSearchListingCompositionTests.untilResults(of: service, in: open) {
            $0.server == .finished || ServerSearchListingCompositionTests.stopped($0.server)
        }
        let results = try #require(ServerSearchListingCompositionTests.results(of: service))
        await open.scene.settled { search.search(for: "budget") }
        await open.scene.settle { search.page.cards.contains { $0.result.record.event == Self.older } }
        let card = try #require(search.page.cards.first { $0.result.record.event == Self.older })
        let role = card.accessibilityRole()
        let label = card.accessibilityLabel()
        var pressed = false
        await open.scene.settled { pressed = card.accessibilityPerformPress() }
        await open.scene.settle { open.scene.milestones.milestones.contains(.eventShown(room: Self.room, event: Self.older)) }
        let rest = await open.scene.rest()
        let searches = open.scene.transport.count(.post, Self.searchPath)
        let contextRequests = open.scene.transport.paths.filter { $0.contains("/context/") }.count
        let shownRoom = open.session.shownRoom
        await open.close()

        // Assert
        #expect(offer == .offered)
        #expect(local == [Self.newer])
        #expect(results.hits.map(\.event) == [Self.newer, Self.older])
        #expect(results.hits.map(results.source(of:)) == [.local, .server])
        #expect(role == .cell)
        #expect(label?.contains("budget plan") == true)
        #expect(pressed)
        #expect(rest == .resting)
        #expect(searches == 1)
        #expect(shownRoom == Self.room)
        #expect(contextRequests == 0)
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
