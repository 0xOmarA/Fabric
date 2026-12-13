import AppKit
import FabricAccount
import FabricAppRole
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// Delivers Slack's search keys to a window owned by the test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchCallShortcutTests {
    @Test func aMissInTheSidebarKeepsTheQueryEditableAndReturnsToTheDraft() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        let field = open.session.list.findField
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)

        // Act
        editor.insertText("morning train", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let toolbar = open.window.searchField
        let search = try #require(open.window.search)

        // Assert
        #expect(search.isOpen && search.page.model.text.text == "morning train")
        #expect(toolbar.field.stringValue == "morning train")
        #expect(toolbar.focused && toolbar.field.currentEditor() === window.firstResponder)
        #expect(toolbar.driver.panel.isHidden)
        toolbar.escape()
        #expect(!search.isOpen && window.firstResponder === composer)
        #expect(field.stringValue.isEmpty && open.session.list.findText.isEmpty)

        window.makeFirstResponder(field)
        let find = try #require(field.currentEditor() as? NSTextView)
        find.insertText("morning train", replacementRange: NSRange(location: NSNotFound, length: 0))
        find.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(field.stringValue.isEmpty && field.currentEditor() === find)
        find.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(window.firstResponder === composer)
        await open.close()
    }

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

    /// Saved filter commands edit the query and open the rebuilt filter list in the actual search field.
    @Test func savedQuickFiltersUseTheRebuiltSearchField() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = try #require(open.window.window as? ShellWindow)
        let search = open.window.searchField

        // Act
        let focused = try Self.press(MenuKeyEquivalent("g", [.command]), in: open.window)
        let filtered = window.shortcuts.perform("search.hasLink")
        let query = search.field.stringValue
        let openedFilters = window.shortcuts.perform("search.moreFilters")
        let filters = search.driver.panel.content.sections.first
        await open.close()

        // Assert
        #expect(focused && filtered && query.contains("has:link"))
        #expect(openedFilters && filters?.header == .filterList)
        #expect(filters?.rows.contains(.modifier(.in)) == true)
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
        let (taken, textSystemBeeps) = try AppKitBeeps.expecting {
            try Self.press(MenuKeyEquivalent("f", [.command]), in: open.window)
        }
        let stayed = window.firstResponder === editor && editor.hasMarkedText()
        editor.unmarkText()
        await open.close()

        // Assert
        #expect(taken && stayed)
        #expect(textSystemBeeps.allSatisfy { $0.contains("noop:") })
    }

    /// A rebound search command takes a Control chord, and the menu drops its previous equivalent.
    @Test func conversationSearchUsesItsChangedBinding() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        let command = SearchCallFileShortcuts.findInConversation
        let bindings = ShortcutBindings.shared
        let initial = bindings.keys(for: command)
        defer { bindings.set(initial, for: command) }
        let changed = MenuKeyEquivalent("g", [.control, .option, .shift])
        let original = try #require(initial.first)
        let event = try #require(MenuReachabilityTests.keyDown(changed, in: window))
        window.makeFirstResponder(composer)

        // Act
        let choice = bindings.set([changed], for: command)
        _ = try Self.press(original, in: open.window)
        let focusAfterOld = window.firstResponder === composer
        window.sendEvent(event)
        let scope = open.window.searchField.field.stringValue
        let entries = MenuSweep(window: open.window).entries(from: window.firstResponder)
        let menuKeys = entries.filter { !$0.hidden && $0.item.representedObject as? String == command.id }.compactMap { MenuKeyEquivalent(of: $0.item) }
        await open.close()

        // Assert
        #expect(choice == .available)
        #expect(focusAfterOld)
        #expect(scope.hasPrefix("in:"))
        #expect(menuKeys == [changed])
    }

    /// Changed Find Next and Previous assignments move the chosen result in the production page.
    @Test func changedFindKeysStepThroughRealSearchResults() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 3)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let search = try #require(open.window.search)
        let window = try #require(open.window.window)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 3 }
        let first = try #require(search.page.cards.first?.result.record.event)
        let last = try #require(search.page.cards.last?.result.record.event)
        let originalSelection = search.page.chosen
        let bindings = ShortcutBindings.shared
        let next = SearchCallFileShortcuts.findNext
        let previous = SearchCallFileShortcuts.findPrevious
        let saved = [next, previous].map { command in (command, bindings.keys(for: command)) }
        defer { for (command, keys) in saved { bindings.set(keys, for: command) } }
        let old = try #require(next.defaultKeys.first)
        let changed = MenuKeyEquivalent("u", [.command, .control, .option, .shift])
        let event = try #require(MenuReachabilityTests.keyDown(changed, in: window))

        // Act
        let assignedNext = bindings.set([changed], for: next)
        _ = try Self.press(old, in: open.window)
        let afterOld = search.page.chosen
        let movedNext = window.performKeyEquivalent(with: event)
        let afterNext = search.page.chosen
        bindings.set([], for: next)
        let cleared = window.performKeyEquivalent(with: event)
        let afterClear = search.page.chosen
        let assignedPrevious = bindings.set([changed], for: previous)
        let movedPrevious = window.performKeyEquivalent(with: event)
        let afterPrevious = search.page.chosen
        bindings.set(next.defaultKeys, for: next)
        bindings.set(previous.defaultKeys, for: previous)
        let reset = window.performKeyEquivalent(with: event)
        _ = try Self.press(old, in: open.window)
        let afterReset = search.page.chosen
        await open.close()

        // Assert
        #expect(assignedNext == .available && afterOld == originalSelection, "\(next.id)")
        #expect(movedNext && afterNext == first, "\(next.id)")
        #expect(!cleared && afterClear == first, "\(next.id)")
        #expect(assignedPrevious == .available && movedPrevious && afterPrevious == last, "\(previous.id)")
        #expect(!reset && afterReset == first, "\(next.id)")
    }

    /// A room where the call button is unavailable refuses the call shortcut: it queues nothing, so no kind of intent
    /// appears; the account's own work that ends meanwhile (its encryption upkeep after sign-in) does not count
    /// (UNSTABLE 04:57: e2ee.confirmIdentity ended between the two reads).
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
        #expect(Set(after).subtracting(before).isEmpty, "before \(before), after \(after)")
    }

    /// Holding the huddle chord still represents one explicit press.
    @Test func holdingTheHuddleChordInvokesTheControlOnce() throws {
        // Arrange
        let command = SearchCallFileShortcuts.toggleCall
        let key = try #require(command.defaultKeys.first)
        let bindings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: bindings)
        var presses = 0
        dispatcher.register(command, isEnabled: { true }, repetition: .singlePress) { presses += 1 }
        let initial = try Self.callEvent(key, repeatPress: false)
        let held = try Self.callEvent(key, repeatPress: true)

        // Act
        let first = dispatcher.handle(initial, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)
        let repeated = dispatcher.handle(held, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)

        // Assert
        #expect(first == .handled && repeated == .handled)
        #expect(presses == 1)
    }

    /// Every fixed pane opens on its assigned key in Settings, and only there.
    @Test(arguments: SearchCallFileShortcuts.settingsPanes.map(\.1))
    func unboundSettingsPaneTakesAnAssignmentInItsOwnWindow(_ pane: SettingsPaneKind) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let initial: SettingsPane = pane == .notifications ? .appearance : .notifications
        open.window.openSettings(initial)
        let settings = try #require(open.window.settings)
        let window = try #require(settings.window)
        let main = try #require(open.window.window)
        let command = try #require(SearchCallFileShortcuts.settingsPanes.first { $0.1 == pane }?.0)
        let bindings = ShortcutBindings.shared
        let original = bindings.keys(for: command)
        defer { bindings.set(original, for: command) }
        let key = MenuKeyEquivalent("j", [.control, .option, .shift])
        let settingsKey = try #require(MenuReachabilityTests.keyDown(key, in: window))
        let mainKey = try #require(MenuReachabilityTests.keyDown(key, in: main))

        // Act
        let assigned = bindings.set([key], for: command)
        let takenByMain = main.performKeyEquivalent(with: mainKey)
        let afterMain = settings.model.pane
        window.sendEvent(settingsKey)
        let afterSettings = settings.model.pane
        _ = bindings.set([], for: command)
        settings.model.select(initial)
        let takenAfterClear = window.performKeyEquivalent(with: settingsKey)
        let afterClear = settings.model.pane
        _ = bindings.set(command.defaultKeys, for: command)
        let takenAfterReset = window.performKeyEquivalent(with: settingsKey)
        let afterReset = settings.model.pane
        await open.close()

        // Assert
        #expect(original.isEmpty, "\(command.id)")
        #expect(assigned == .available, "\(command.id)")
        #expect(!takenByMain && afterMain == initial, "\(command.id)")
        #expect(afterSettings == pane.pane, "\(command.id)")
        #expect(!takenAfterClear && afterClear == initial, "\(command.id)")
        #expect(!takenAfterReset && afterReset == initial, "\(command.id)")
    }

    /// An assigned account tab key selects the correct tab while keeping the same account.
    @Test(arguments: SearchCallFileShortcuts.accountSettingsTabs.map(\.1))
    func accountTabUsesItsAssignmentInSettings(_ tab: AccountSettingsTab) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let initial: SettingsPane = .account(open.account.key, tab: tab == .devices ? .accountInformation : .devices)
        open.window.openSettings(initial)
        let settings = try #require(open.window.settings)
        let window = try #require(settings.window)
        let command = try #require(SearchCallFileShortcuts.accountSettingsTabs.first { $0.1 == tab }?.0)
        let bindings = ShortcutBindings.shared
        let original = bindings.keys(for: command)
        defer { bindings.set(original, for: command) }
        let key = MenuKeyEquivalent("j", [.command, .control, .option])
        let event = try #require(MenuReachabilityTests.keyDown(key, in: window))

        // Act
        let assigned = bindings.set([key], for: command)
        let taken = window.performKeyEquivalent(with: event)
        let shown = settings.model.pane
        bindings.set([], for: command)
        settings.model.select(initial)
        let cleared = window.performKeyEquivalent(with: event)
        let afterClear = settings.model.pane
        bindings.set(command.defaultKeys, for: command)
        let reset = window.performKeyEquivalent(with: event)
        await open.close()

        // Assert
        #expect(original.isEmpty && assigned == .available, "\(command.id)")
        #expect(taken && shown == .account(open.account.key, tab: tab), "\(command.id)")
        #expect(!cleared && afterClear == initial, "\(command.id)")
        #expect(!reset && !bindings.hasOverride(for: command), "\(command.id)")
    }

    /// Reassigned media preferences write the same values as the visible controls in Settings.
    @Test func changedKeysWriteTheVisibleMediaPreferences() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.messagesAndMedia)
        let settings = try #require(open.window.settings)
        let window = try #require(settings.window)
        _ = settings.panes.content(for: .messagesAndMedia)
        let local = settings.panes.local
        local.change { values in
            values.correctsSpelling = true
            values.downloadLimit = 123
        }
        let settingsIDs = ["settings.downloadNever", "settings.downloadOneMB", "settings.downloadFiveMB", "settings.downloadTwentyMB"]
        let commands = try settingsIDs.map { id in try #require(ShortcutRegistry.commands.first { $0.id == id }) }
        let spelling = try #require(ShortcutRegistry.commands.first { $0.id == "settings.toggleAutomaticSpelling" })
        let bindings = ShortcutBindings.shared
        let saved = (commands + [spelling]).map { command in (command, bindings.keys(for: command)) }
        defer { for (command, keys) in saved { bindings.set(keys, for: command) } }
        let custom = MenuKeyEquivalent("j", [.command, .control, .option])
        let key = try #require(MenuReachabilityTests.keyDown(custom, in: window))
        var values: [Int64] = []
        var missed: [String] = []

        // Act
        for command in commands {
            let assigned = bindings.set([custom], for: command)
            let taken = window.performKeyEquivalent(with: key)
            values.append(local.values.downloadLimit)
            bindings.set([], for: command)
            if assigned != .available || !taken || window.performKeyEquivalent(with: key) { missed.append(command.id) }
            bindings.set(command.defaultKeys, for: command)
        }
        let assignedSpelling = bindings.set([custom], for: spelling)
        let tookSpelling = window.performKeyEquivalent(with: key)
        let spelled = local.values.correctsSpelling
        bindings.set([], for: spelling)
        _ = window.performKeyEquivalent(with: key)
        let afterClear = local.values.correctsSpelling
        await open.close()

        // Assert
        #expect(values == [0, 1_048_576, 5_242_880, 20_971_520])
        #expect(missed.isEmpty, "\(missed)")
        #expect(assignedSpelling == .available && tookSpelling && !spelled && !afterClear, "\(spelling.id)")
    }

    /// Builds a call chord for the dispatcher's in-process key path.
    static func callEvent(_ key: MenuKeyEquivalent, repeatPress: Bool) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
            windowNumber: 0, context: nil, characters: key.key, charactersIgnoringModifiers: key.key,
            isARepeat: repeatPress, keyCode: 4))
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
