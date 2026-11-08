import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestScratchTesting
import FabricUI
import Testing

/// Search in the main window (DESIGN.md 3.6) through the production composition: ⌘F's focus, the results card beside
/// the chosen result's conversation, Find in Conversation's scope, and Escape restoring what search covered.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchWindowTests {
    /// ⌘F makes the toolbar's field first responder inside the shortcut handler, so twenty keys posted in the same
    /// main-actor turn, with no wait, all reach the field in order.
    @Test func twentyFastKeysAfterCommandFAllReachTheSearchField() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = try #require(open.window.window)
        let keys = Array("abcdefghijklmnopqrst").map(String.init)

        // Act
        open.window.perform(.search)
        for key in keys {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
            window.sendEvent(event)
        }
        let typed = open.window.searchField.field.stringValue
        await open.close()

        // Assert
        #expect(typed == keys.joined())
    }

    /// Choosing a result shows its conversation in the card beside the results; Escape closes the results and shows the
    /// conversation that was shown when search opened, so the rail tab and the list are as they were.
    @Test func searchFromMentionsReturnsToMentionsOnEscape() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 2 }
        let other = try #require(search.results.content?.cards.first { $0.hit.room == open.rooms[1] })
        await open.scene.settled { search.results.choose(other.hit.event) }
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let beside = open.window.split.splitViewItems.map(\.viewController)

        // Act
        await open.scene.settled { open.window.searchField.escape() }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let after = open.window.split.splitViewItems.count
        let isOpen = search.isOpen
        let text = open.window.searchField.field.stringValue
        await open.close()

        // Assert
        #expect(beside[1] === search.presenter.host)
        #expect(beside.count == 4)
        #expect(after == 3)
        #expect(!isOpen)
        #expect(text == "")
    }

    /// Find in Conversation scopes the field to the shown conversation: Return on the query row searches that
    /// conversation only, and the scope control offers it as its second segment.
    @Test func findInConversationSearchesTheShownConversationOnly() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)

        // Act
        open.window.findInConversation()
        let placeholder = open.window.searchField.field.placeholderString
        open.window.searchField.field.stringValue = "message"
        open.window.searchField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: open.window.searchField.field))
        await open.scene.settled { open.window.searchField.act(on: 0) }
        await open.scene.settle { search.results.content?.cards.isEmpty == false }
        let rooms = Set(search.results.content?.cards.map(\.hit.room) ?? [])
        let segments = search.results.header.scope.segmentCount
        let selected = search.results.header.scope.selectedSegment
        await open.close()

        // Assert
        #expect(placeholder == "Search in \u{2068}#Room 0\u{2069}")
        #expect(rooms == [open.rooms[0]])
        #expect(segments == 2)
        #expect(selected == 1)
    }
}
