import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The results header's controls occupy reachable points in the composed window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchHeaderPointerWindowTests {
    /// The category menu and filter chips are reachable beside a conversation. The close circle takes the first click.
    @Test func headerControlsAnswerThePointerInTheMainWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let controller = open.window
        let window = try #require(controller.window)
        let content = try #require(window.contentView)
        let first = try #require(open.rooms.first)
        let other = try #require(open.rooms.last)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(first, anchor: .liveEnd, thread: .main) }
        let search = try #require(controller.search)
        let page = search.page
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { page.cards.count == 4 }
        let card = try #require(page.cards.first { $0.result.record.room == other })
        await open.scene.settled { page.choose(card.result.record.event) }
        await open.scene.settle { open.session.shownRoom == other && !controller.paneCurtainShows }
        window.layoutIfNeeded()
        let controls: [NSView] = [page.categoryPicker] + page.chips
        let close = controller.header.closeControl

        // Act
        let reaches = (controls + [close]).map { control in
            let frame = control.convert(control.bounds, to: nil)
            let point = CGPoint(x: frame.midX, y: frame.midY)
            let hit = content.hitTest(point)
            return hit.map { $0 === control || $0.isDescendant(of: control) } ?? false
        }
        let firstClicks = controls.map { $0.acceptsFirstMouse(for: nil) }
        let closeFirstClick = close.acceptsFirstMouse(for: nil)
        let sortEnabled = page.sortButton.isEnabled
        let sortChoices = page.model.sorts.count
        await open.close()

        // Assert
        #expect(page.categoryPicker.itemArray.filter { !$0.isHidden }.count == SearchResultKind.allCases.count)
        #expect(reaches.allSatisfy { $0 }, "\(reaches)")
        #expect(firstClicks.allSatisfy { !$0 })
        #expect(closeFirstClick)
        #expect(sortEnabled == (sortChoices > 1))
    }
}
