import AppKit
import FabricAPI
import FabricPresentation
import FabricAppRole
import FabricTestScratchTesting
import FabricUI
import Testing

/// Slack's Mac navigation keys through the production window and its menu.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NavigationShortcutTests {
    /// Both switcher keys put the next character into the toolbar's conversation search.
    @Test(arguments: ["k", "t"])
    func switcherTakesFocus(_ key: String) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)

        // Act
        let handled = try Self.press(key, [.command], in: window, controller: open.window)
        let typed = try #require(ConversationMenuTests.key("r", [], in: window))
        window.sendEvent(typed)
        let search = open.window.searchField.field.stringValue
        let draft = composer.string
        await open.close()

        // Assert
        #expect(handled)
        #expect(search == "r")
        #expect(draft.isEmpty)
    }

    /// Option-arrow opens the adjacent conversation and retains the sidebar's navigation focus.
    @Test func optionArrowsOpenAdjacentConversations() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let original = try #require(open.session.list.displayed.first?.id)
        let other = try #require(open.session.list.displayed.last?.id)
        try await open.showRoomWithRows(original)
        let window = try #require(open.window.window)
        window.makeFirstResponder(open.session.list.table)

        // Act
        let next = try Self.press(MenuKeyEquivalent.downArrow, [.option], in: window, controller: open.window)
        let afterNext = open.session.shownRoom
        let previous = try Self.press(MenuKeyEquivalent.upArrow, [.option], in: window, controller: open.window)
        let afterPrevious = open.session.shownRoom
        let focus = open.window.focusedRegion
        await open.close()

        // Assert
        #expect(next && previous)
        #expect(afterNext == other)
        #expect(afterPrevious == original)
        #expect(focus == .list)
    }

    /// All Unreads opens the grouped unread view and keeps it open when pressed again.
    @Test func allUnreadsIsAnOpenAction() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let window = try #require(open.window.window)
        let startedClosed = open.window.unreadsList == nil

        // Act
        let first = try Self.press("a", [.command, .shift], in: window, controller: open.window)
        let shown = open.window.unreadsList != nil
        let second = try Self.press("a", [.command, .shift], in: window, controller: open.window)
        let stillShown = open.window.unreadsList != nil
        await open.close()

        // Assert
        #expect(startedClosed)
        #expect(first && second)
        #expect(shown && stillShown)
    }

    /// A right-panel close key can close an open panel and leaves a closed panel closed.
    @Test func closeRightPanelDoesNotReopenIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        open.window.perform(.members)
        let startedOpen = open.window.split.isRightCardShown

        // Act
        let handled = try Self.press(".", [.command], in: window, controller: open.window)
        let closed = !open.window.split.isRightCardShown
        _ = try Self.press(".", [.command], in: window, controller: open.window)
        let stillClosed = !open.window.split.isRightCardShown
        await open.close()

        // Assert
        #expect(startedOpen)
        #expect(handled)
        #expect(closed && stillClosed)
    }

    /// A marked composition keeps the keyboard while a window-level shortcut would otherwise take focus.
    /// The test process has no input method, so AppKit reports the unhandled text command.
    @Test func switcherLeavesMarkedTextInTheComposer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        composer.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        let (handled, beeps) = try AppKitBeeps.expecting {
            try Self.press("k", [.command], in: window, controller: open.window)
        }
        let focused = window.firstResponder
        let marked = composer.hasMarkedText()
        let input = composer.string
        composer.unmarkText()
        await open.close()

        // Assert
        #expect(handled)
        #expect(beeps.count == 1 && beeps.first?.contains("noop:") == true)
        #expect(focused === composer)
        #expect(marked)
        #expect(input == "にほんご")
    }

    /// The profile menu omits Status for a guest, so its shortcut leaves Settings closed.
    @Test func guestStatusShortcutDoesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        let window = try #require(open.window.window)
        let before = open.window.settings?.window
        let pane = open.window.settingsModel.pane

        // Act
        let handled = try Self.press("y", [.command, .shift], in: window, controller: open.window)
        let after = open.window.settings?.window
        let afterPane = open.window.settingsModel.pane
        await open.close()

        // Assert
        #expect(handled)
        #expect(after === before)
        #expect(afterPane == pane)
    }

    /// A custom Show When I'm Online shortcut acts on the current presence setting.
    @Test func reboundPresenceShortcutTogglesItsCurrentValue() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let presence = open.session.settings.presence
        await open.scene.settle { presence.showOnline == .shown }
        let bindings = ShortcutBindings.shared
        let command = NavigationShortcuts.onlineVisibility
        let key = MenuKeyEquivalent("g", [.command, .option, .control])
        defer { bindings.set(command.defaultKeys, for: command) }
        let assigned = bindings.set([key], for: command)
        let window = try #require(open.window.window)

        // Act
        let handled = try Self.press(key.key, key.modifiers.mask, in: window, controller: open.window)
        await open.scene.settle { presence.showOnline == .hidden }
        let after = presence.showOnline
        await open.close()

        // Assert
        #expect(assigned == .available)
        #expect(handled)
        #expect(after == .hidden)
    }

    /// A custom Messages shortcut applies in the tab strip, while Control-1 selects Home from the list.
    @Test func conversationTabAndHomeShortcutsUseTheirFocusScopes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        open.session.chooseView(.directMessages)
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) }
        open.window.perform(.threads)
        let tab = try #require(zip(HeaderTab.allCases, open.window.header.tabs).first { $0.0 == .threads }?.1)
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(window.makeFirstResponder(tab))
        let command = try #require(NavigationShortcuts.tabs.first { $0.0 == .messages }?.1)
        let bindings = ShortcutBindings.shared
        let previous = bindings.keys(for: command)
        defer { bindings.set(previous, for: command) }
        let key = MenuKeyEquivalent("7", [.control, .option, .shift])
        try #require(bindings.set([key], for: command) == .available)

        // Act
        let headerHandled = try Self.press(key.key, key.modifiers.mask, in: window, controller: open.window)
        let selected = open.window.shownTab
        let fromHeader = open.window.shell.rail.chosenTab
        window.makeFirstResponder(open.session.list.table)
        let sidebarHandled = try Self.press("1", [.control], in: window, controller: open.window)
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) }
        let fromSidebar = open.window.shell.rail.chosenTab
        await open.close()

        // Assert
        #expect(headerHandled && sidebarHandled)
        #expect(selected == .messages)
        #expect(fromHeader == .directMessages)
        #expect(fromSidebar == .home)
    }

    /// Unmodified F6 moves focus from the message box as it does from the sidebar (the lead's decision of 2026-11-23:
    /// F1 and F6 work from the message box, as in Slack; bare function keys are not typing). Fails if the message box
    /// keeps F6.
    @Test func bareFocusShortcutLeavesTheMessageBoxAsTheSidebar() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        let character = String(UnicodeScalar(UInt32(NSF6FunctionKey)).map(Character.init) ?? " ")
        let event = try #require(ConversationMenuTests.key(character, [], in: window))
        window.makeFirstResponder(composer)

        // Act
        window.sendEvent(event)
        let fromComposer = open.window.focusedRegion
        let leftComposer = window.firstResponder !== composer
        window.makeFirstResponder(open.session.list.table)
        _ = window.performKeyEquivalent(with: event)
        let fromSidebar = open.window.focusedRegion
        await open.close()

        // Assert
        #expect(leftComposer)
        #expect(fromComposer != nil && fromComposer != .composer)
        #expect(fromSidebar == .sidebarDivider)
    }

    /// The divider's arrows resize it only after focus reaches its own stop.
    @Test func sidebarDividerTakesArrowKeysOnlyWithFocus() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        let sidebar = open.window.shell.listPane.view
        let divider = open.window.shell.sidebarDivider
        let right = try #require(WindowFocusOrderTests.key(.rightArrow, in: window))
        let left = try #require(WindowFocusOrderTests.key(.leftArrow, in: window))
        let tab = try #require(WindowFocusOrderTests.tab(backward: false, in: window))
        let initial = sidebar.frame.width
        window.makeFirstResponder(open.session.list.table)

        // Act
        _ = window.performKeyEquivalent(with: right)
        let fromList = sidebar.frame.width
        let focused = window.makeFirstResponder(divider)
        window.sendEvent(right)
        let wider = sidebar.frame.width
        window.sendEvent(left)
        let restored = sidebar.frame.width
        window.sendEvent(tab)
        let focusAfterTab = open.window.focusedRegion
        await open.close()

        // Assert
        #expect(focused)
        #expect(fromList == initial)
        #expect(wider > initial)
        #expect(restored == initial)
        #expect(focusAfterTab == .conversation)
    }

    /// Delivers an in-process window event, then uses the enabled menu target when the offscreen window yields to the menu.
    @discardableResult
    private static func press(
        _ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow, controller: MainWindowController
    ) throws -> Bool {
        let event = try #require(ConversationMenuTests.key(key, modifiers, in: window))
        if window.performKeyEquivalent(with: event) {
            return true
        }
        let equivalent = MenuKeyEquivalent(key, MenuModifiers(modifiers))
        let entries = MenuSweep(window: controller).entries(from: window.firstResponder)
        guard let entry = entries.first(where: { !$0.hidden && $0.enabled && MenuKeyEquivalent(of: $0.item) == equivalent }),
            let action = entry.item.action
        else {
            return false
        }
        return NSApp.sendAction(action, to: entry.target, from: entry.item)
    }
}
