import AppKit
import FabricStrings
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Testing

/// The dispatcher uses live assignments and the same enabled check as the menu.
@MainActor
@Suite
struct ShortcutRegistryTests {
    /// A rebind takes effect immediately and obeys the registered scope and availability.
    @Test
    func rebindReachesOnlyTheEnabledScope() throws {
        // Arrange
        let old = MenuKeyEquivalent("a", [.command])
        let new = MenuKeyEquivalent("x", [.command, .shift])
        let command = ShortcutCommand("test.message", title: .menuCopy, keys: [old], scope: .message)
        let settings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: settings)
        var inScope = false
        var enabled = false
        var calls = 0
        dispatcher.register(command, isInScope: { inScope }, isEnabled: { enabled }) { calls += 1 }
        let oldEvent = try event(old)
        let newEvent = try event(new)
        // Act
        let result = settings.set([new], for: command)
        let wrong = dispatcher.handle(newEvent, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)
        inScope = true
        let disabled = dispatcher.handle(newEvent, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)
        let beforeEnabled = calls
        enabled = true
        let stale = dispatcher.handle(oldEvent, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)
        let active = dispatcher.handle(newEvent, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)
        // Assert
        #expect(result == .available)
        #expect(wrong == .notHandled)
        #expect(disabled == .handled)
        #expect(beforeEnabled == 0)
        #expect(stale == .notHandled)
        #expect(active == .handled)
        #expect(calls == 1)
    }

    /// Every registry command has its own live assignment, including unbound commands.
    @Test(arguments: ShortcutRegistry.commands.map(\.id))
    func everyCommandCanRebindClearAndReset(_ id: String) throws {
        // Arrange
        let command = try #require(ShortcutRegistry.commands.first { $0.id == id })
        let settings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: settings)
        let new = MenuKeyEquivalent("ꟻ", [.control, .option, .command])
        var calls = 0
        dispatcher.register(command, isEnabled: { true }) { calls += 1 }
        let newEvent = try event(new)
        let defaults = try command.defaultKeys.map(event)
        // Act
        let assigned = settings.set([new], for: command)
        let rebound = deliver(newEvent, to: dispatcher)
        let stale = defaults.map { deliver($0, to: dispatcher) }
        let cleared = settings.set([], for: command)
        let afterClear = deliver(newEvent, to: dispatcher)
        let reset: ShortcutBindingCheck
        if command.pointerDefault != nil {
            settings.resetPointerGesture(for: command)
            reset = .available
        } else {
            reset = settings.set(command.defaultKeys, for: command)
        }
        let restored = defaults.map { deliver($0, to: dispatcher) }
        // Assert
        #expect(assigned == .available, "\(id)")
        #expect(rebound == .handled, "\(id)")
        #expect(stale.allSatisfy { $0 == .notHandled }, "\(id)")
        #expect(cleared == .available && afterClear == .notHandled, "\(id)")
        #expect(reset == .available && !settings.hasOverride(for: command), "\(id)")
        #expect(restored.allSatisfy { $0 == .handled } && calls == 1 + defaults.count, "\(id)")
    }

    /// A pointer default can be cleared, replaced with a keyboard key, and restored.
    @Test func pointerDefaultCanBeClearedReboundAndRestored() {
        // Arrange
        let command = NavigationShortcuts.allSections
        let settings = ShortcutBindings(commands: [command])
        let key = MenuKeyEquivalent("s", [.option, .control])

        // Act
        let initial = settings.pointerGesture(for: command)
        let initialPanel = ShortcutCatalog.panelRows(bindings: settings, commands: [command]).first { $0.id == "slack.38" }?.keys
        settings.set([], for: command)
        let cleared = settings.pointerGesture(for: command)
        settings.set([key], for: command)
        let rebound = settings.keys(for: command)
        let gestureAfterRebind = settings.pointerGesture(for: command)
        let reboundPanel = ShortcutCatalog.panelRows(bindings: settings, commands: [command]).first { $0.id == "slack.38" }?.keys
        settings.resetPointerGesture(for: command)
        let reset = settings.pointerGesture(for: command)

        // Assert
        #expect(initial == .click(.option))
        #expect(initialPanel == "⌥Click")
        #expect(reboundPanel == key.display)
        #expect(cleared == nil && gestureAfterRebind == nil)
        #expect(rebound == [key])
        #expect(reset == initial && !settings.hasOverride(for: command))
    }

    /// A message key leaves ordinary text entry and an active input method alone.
    @Test
    func messageKeysDoNotRunWhileTyping() throws {
        // Arrange
        let key = MenuKeyEquivalent("r", [])
        let command = ShortcutCommand("test.react", title: .menuTapback, keys: [key], scope: .message)
        let bindings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: bindings)
        var calls = 0
        dispatcher.register(command, isEnabled: { true }) { calls += 1 }
        let keyEvent = try event(key)
        // Act
        let text = dispatcher.handle(keyEvent, textHasFocus: true, hasMarkedText: false, windowUnderSheet: false)
        let marked = dispatcher.handle(keyEvent, textHasFocus: true, hasMarkedText: true, windowUnderSheet: false)
        let before = calls
        let transcript = deliver(keyEvent, to: dispatcher)
        // Assert
        #expect(text == .notHandled && marked == .notHandled)
        #expect(before == 0)
        #expect(transcript == .handled && calls == 1)
    }

    /// Conflicts are refused until a move is confirmed, and forbidden keys never become assignments.
    @Test
    func conflictsAndPlatformKeysAreCheckedBeforeChanges() {
        // Arrange
        let from = MenuKeyEquivalent("a", [.command])
        let to = MenuKeyEquivalent("b", [.command])
        let first = ShortcutCommand("test.first", title: .menuCopy, keys: [from], scope: .window)
        let second = ShortcutCommand("test.second", title: .menuPaste, keys: [to], scope: .sidebar)
        let bindings = ShortcutBindings(commands: [first, second])
        // Act
        let conflict = bindings.set([to], for: first)
        let before = bindings.keys(for: second)
        let reserved = bindings.set([MenuKeyEquivalent(" ", [.command])], for: first)
        let bare = bindings.set([MenuKeyEquivalent("a", [])], for: first)
        let moved = bindings.set([to], for: first, movingConflicts: true)
        // Assert
        #expect(conflict == .conflict([second.id]))
        #expect(before == [to])
        #expect(reserved == .reserved && bare == .modifierRequired)
        #expect(moved == conflict)
        #expect(bindings.keys(for: first) == [to] && bindings.keys(for: second).isEmpty)
    }

    /// Assignments and cleared keys survive reopening a settings database. Retired commands are dropped.
    @Test(.scratchDirectory)
    func overridesPersistAndUnknownCommandsAreDropped() throws {
        // Arrange
        let suite = try TestScratch.newDefaultsDomain(named: "shortcuts")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let a = WindowShortcuts.copy
        let b = WindowShortcuts.cut
        let c = WindowShortcuts.paste
        let settings = ShortcutBindings(defaults: defaults, commands: [a, b, c])
        let custom = MenuKeyEquivalent("l", [.control, .command])
        // Act
        settings.set([custom], for: a)
        settings.set([], for: b)
        settings.set([MenuKeyEquivalent("v", [.control, .command])], for: c)
        let reopened = ShortcutBindings(defaults: defaults, commands: [a, b])
        let restoredAppVersion = ShortcutBindings(defaults: defaults, commands: [a, b, c])
        // Assert
        #expect(reopened.keys(for: a) == [custom])
        #expect(reopened.hasOverride(for: b) && reopened.keys(for: b).isEmpty)
        #expect(reopened.changedCount == 2)
        #expect(!restoredAppVersion.hasOverride(for: c))
    }

    /// Restore Defaults discards every assignment in a mixed set of edits and clears.
    @Test
    func restoreMatchesAFreshInstallAfterFiftyChanges() {
        // Arrange
        let commands = ShortcutRegistry.commands
        let settings = ShortcutBindings(commands: commands)
        let fresh = ShortcutBindings(commands: commands)
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        var state = 73
        // Act
        for _ in 0..<50 {
            state = (state * 1_103 + 12_345) % 65_521
            guard let command = commands.dropFirst(state % commands.count).first,
                  let letter = letters.dropFirst(state % letters.count).first else { continue }
            let key = MenuKeyEquivalent(String(letter), [.control, .option, .shift, .command])
            settings.set(state.isMultiple(of: 3) ? [] : [key], for: command, movingConflicts: true)
        }
        let changes = settings.changedCount
        settings.restoreDefaults()
        // Assert
        #expect(changes > 0)
        #expect(settings.changedCount == 0)
        for command in commands {
            #expect(settings.keys(for: command) == fresh.keys(for: command), "\(command.id)")
        }
    }

    /// The built menu and the panel follow the live assignments used by Settings.
    @Test
    func openMenuAndPanelFollowAnAssignment() throws {
        // Arrange
        let command = WindowShortcuts.fabricHelp
        let bindings = ShortcutBindings()
        let menu = MainMenuBuilder.build(bindings: bindings)
        let item = try #require(MainMenuTests.items(of: menu.menu).first { $0.representedObject as? String == command.id })
        let new = MenuKeyEquivalent("l", [.control, .command])
        // Act
        bindings.set([new], for: command)
        let assignedMenu = MenuKeyEquivalent(of: item)
        let assignedPanel = ShortcutCatalog.panelRows(bindings: bindings).first { $0.id == "slack.98" }
        bindings.set([], for: command)
        let clearedMenu = MenuKeyEquivalent(of: item)
        let clearedPanel = ShortcutCatalog.panelRows(bindings: bindings).first { $0.id == "slack.98" }
        bindings.restoreDefaults()
        // Assert
        #expect(assignedMenu == new)
        #expect(assignedPanel?.keys == ShortcutCatalog.keyLabels([new]))
        #expect(clearedMenu == nil)
        #expect(clearedPanel?.keys == ShortcutCatalog.keyLabels([]))
        #expect(MenuKeyEquivalent(of: item) == command.defaultKeys.first)
    }

    /// Delivers a key with no text input or sheet owning the focus.
    private func deliver(_ event: NSEvent, to dispatcher: ShortcutDispatcher) -> KeyEquivalentAnswer {
        dispatcher.handle(event, textHasFocus: false, hasMarkedText: false, windowUnderSheet: false)
    }

    /// A key event made in the test process.
    private func event(_ key: MenuKeyEquivalent) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0,
            windowNumber: 0, context: nil, characters: key.key, charactersIgnoringModifiers: key.key,
            isARepeat: false, keyCode: 0))
    }
}
