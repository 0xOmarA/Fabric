import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// Result cards answer a click through the normal window and keep its history until a result is committed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchResultsPointerWindowTests {
    /// A click selects the visible result it reaches and previews the event without visiting it.
    @Test func aClickSelectsAndPreviewsExactlyOneResult() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        let first = try #require(open.rooms.first)
        let second = try #require(open.rooms.last)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(first, anchor: .liveEnd, thread: .main) }
        let history = controller.history.entries
        let search = try #require(controller.search)
        let page = search.page
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { page.cards.count == 4 }
        let card = try #require(page.cards.first { $0.result.record.room == second })
        let target = card.result.record.event
        let frame = card.convert(card.bounds, to: nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        // Act
        await open.scene.settled { card.mouseDown(with: click) }
        await open.scene.settle { open.session.shownRoom == second }
        let chosen = page.cards.filter(\.chosen).map(\.result.record.event)
        let shown = open.session.shownRoom
        let visited = controller.history.entries
        let resultsOpen = search.isOpen
        await open.close()

        // Assert
        #expect(chosen == [target])
        #expect(shown == second)
        #expect(visited == history)
        #expect(resultsOpen)
    }
}
