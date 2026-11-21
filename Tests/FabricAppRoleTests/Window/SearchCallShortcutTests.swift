import AppKit
import FabricAppRole
import FabricTestScratchTesting
import FabricUI
import Testing

/// Delivers Slack's search keys to a window owned by the test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchCallShortcutTests {
    /// Command-F scopes the query and leaves the insertion point in the search editor.
    @Test func commandFSearchesTheShownConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let editor = try #require(open.window.pane.composer?.textView)
        let window = try #require(open.window.window)
        window.makeFirstResponder(editor)

        // Act
        let taken = try Self.press(MenuKeyEquivalent("f", [.command]), in: open.window)
        let search = open.window.searchField
        let focused = search.field.currentEditor() === window.firstResponder && search.focused
        let query = search.field.stringValue
        await open.close()

        // Assert
        #expect(taken)
        #expect(focused)
        #expect(query.hasPrefix("in:"))
    }

    /// Command-G opens account-wide search before a results page exists.
    @Test func commandGStartsAccountSearch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let editor = try #require(open.window.pane.composer?.textView)
        let window = try #require(open.window.window)
        window.makeFirstResponder(editor)

        // Act
        let taken = try Self.press(MenuKeyEquivalent("g", [.command]), in: open.window)
        let search = open.window.searchField
        let focused = search.field.currentEditor() === window.firstResponder && search.focused
        let query = search.field.stringValue
        await open.close()

        // Assert
        #expect(taken)
        #expect(focused)
        #expect(query.isEmpty)
    }

    /// A conversation shortcut cannot take focus while the input method has marked text.
    @Test func conversationSearchLeavesMarkedTextWithTheComposer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let editor = try #require(open.window.pane.composer?.textView)
        let window = try #require(open.window.window)
        window.makeFirstResponder(editor)
        editor.setMarkedText("候", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())

        // Act
        _ = try Self.press(MenuKeyEquivalent("f", [.command]), in: open.window)
        let stayed = window.firstResponder === editor && editor.hasMarkedText()
        editor.unmarkText()
        await open.close()

        // Assert
        #expect(stayed)
    }

    /// A room where the call button is unavailable refuses the call shortcut.
    @Test func callShortcutDoesNothingInAGroupRoom() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, crowdedIn: [0])
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window as? ShellWindow)
        let command = SearchCallFileShortcuts.toggleCall
        let event = try #require(MenuReachabilityTests.keyDown(MenuKeyEquivalent("h", [.command, .shift]), in: window))
        let before = try await open.scene.intentKinds(of: open.account.key)

        // Act
        let taken = window.performKeyEquivalent(with: event)
        let enabled = window.shortcuts.canPerform(command.id)
        let after = try await open.scene.intentKinds(of: open.account.key)
        let rooms = open.session.calls.coordinator.callRooms
        await open.close()

        // Assert
        #expect(taken)
        #expect(!enabled)
        #expect(rooms.isEmpty)
        #expect(before == after)
    }

    /// Delivers the event to the window's views, then to a validated item of its own menu bar.
    static func press(_ key: MenuKeyEquivalent, in controller: MainWindowController) throws -> Bool {
        let window = try #require(controller.window)
        let event = try #require(MenuReachabilityTests.keyDown(key, in: window))
        if window.performKeyEquivalent(with: event) {
            return true
        }
        for entry in MenuSweep(window: controller).entries(from: window.firstResponder)
        where entry.enabled && !entry.hidden && MenuKeyEquivalent(of: entry.item) == key {
            if let target = entry.target, let action = entry.item.action,
                NSApplication.shared.sendAction(action, to: target, from: entry.item)
            {
                return true
            }
        }
        return false
    }
}
