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
        let old = MenuKeyEquivalent("a", [.command])
        let new = MenuKeyEquivalent("x", [.command, .shift])
        let command = ShortcutCommand("test.message", title: .menuCopy, keys: [old], scope: .message)
        let settings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: settings)
        let window = window(dispatching: dispatcher)
        var inScope = false
        var enabled = false
        var calls = 0
        dispatcher.register(command, isInScope: { inScope }, isEnabled: { enabled }) { calls += 1 }
        let oldEvent = try event(old, in: window)
        let newEvent = try event(new, in: window)

        let result = settings.set([new], for: command)
        let wrong = window.performKeyEquivalent(with: newEvent)
        inScope = true
        let disabled = window.performKeyEquivalent(with: newEvent)
        let beforeEnabled = calls
        enabled = true
        let stale = window.performKeyEquivalent(with: oldEvent)
        let active = window.performKeyEquivalent(with: newEvent)

        #expect(result == .available)
        #expect(!wrong)
        #expect(disabled)
        #expect(beforeEnabled == 0)
        #expect(!stale)
        #expect(active)
        #expect(calls == 1)
    }

    /// Every registry command has its own live assignment, including unbound commands.
    @Test(arguments: ShortcutRegistry.commands.map(\.id))
    func everyCommandCanRebindClearAndReset(_ id: String) throws {
        let command = try #require(ShortcutRegistry.commands.first { $0.id == id })
        let settings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: settings)
        let window = window(dispatching: dispatcher)
        let new = MenuKeyEquivalent("ꟻ", [.control, .option, .command])
        var calls = 0
        dispatcher.register(command, isEnabled: { true }) { calls += 1 }
        let newEvent = try event(new, in: window)
        let defaults = try command.defaultKeys.map { try event($0, in: window) }

        let assigned = settings.set([new], for: command)
        let rebound = window.performKeyEquivalent(with: newEvent)
        let stale = defaults.filter { window.performKeyEquivalent(with: $0) }
        let cleared = settings.set([], for: command)
        let afterClear = window.performKeyEquivalent(with: newEvent)
        let reset: ShortcutBindingCheck
        if command.pointerDefault != nil {
            settings.resetPointerGesture(for: command)
            reset = .available
        } else {
            reset = settings.set(command.defaultKeys, for: command)
        }
        let restored = defaults.filter { window.performKeyEquivalent(with: $0) }

        #expect(assigned == .available, "\(id)")
        #expect(rebound, "\(id)")
        #expect(stale.isEmpty, "\(id)")
        #expect(cleared == .available && !afterClear, "\(id)")
        #expect(reset == .available && !settings.hasOverride(for: command), "\(id)")
        #expect(restored.count == defaults.count && calls == 1 + defaults.count, "\(id)")
    }

    /// F1 and F6 work from the message box (the lead's decision of 2026-11-23, as in Slack): a bare function key reaches
    /// its command while text has focus, unlike a bare letter, and an input method's marked text still keeps it (C103: the
    /// Japanese one converts with F6). Fails if a focused text field keeps F1 or F6, or the input method loses F6.
    @Test func bareFunctionKeysReachTheirCommandsFromText() throws {
        let help = NavigationShortcuts.help
        let section = NavigationShortcuts.nextSection
        let dispatcher = ShortcutDispatcher(commands: [help, section], bindings: ShortcutBindings())
        var ran: [String] = []
        dispatcher.register(help, isEnabled: { true }) { ran.append("help") }
        dispatcher.register(section, isEnabled: { true }) { ran.append("section") }
        let f1 = try Self.functionKey(NSF1FunctionKey, code: 122)
        let f6 = try Self.functionKey(NSF6FunctionKey, code: 97)
        let letter = try Self.functionKey(Int(("a" as Character).asciiValue ?? 0), code: 0)

        let fromText = [f1, f6].map { dispatcher.handle($0, textHasFocus: true, hasMarkedText: false, windowUnderSheet: false) }
        let whileMarked = dispatcher.handle(f6, textHasFocus: true, hasMarkedText: true, windowUnderSheet: false)

        #expect(fromText == [.handled, .handled])
        #expect(ran == ["help", "section"])
        #expect(whileMarked == .notHandled)
        #expect(ShortcutDispatcher.isFunctionKey(f6) && !ShortcutDispatcher.isFunctionKey(letter))
    }

    /// A key-down of the function key `code` (`NSF1FunctionKey` …) with no modifier but the function flag.
    static func functionKey(_ character: Int, code: UInt16) throws -> NSEvent {
        let text = String(Character(try #require(Unicode.Scalar(character))))
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0, windowNumber: 0, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    /// A pointer default can be cleared, replaced with a keyboard key, and restored.
    @Test func pointerDefaultCanBeClearedReboundAndRestored() {
        let command = NavigationShortcuts.allSections
        let settings = ShortcutBindings(commands: [command])
        let key = MenuKeyEquivalent("s", [.option, .control])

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

        #expect(initial == .click(.option))
        #expect(initialPanel == "⌥Click")
        #expect(reboundPanel == key.display)
        #expect(cleared == nil && gestureAfterRebind == nil)
        #expect(rebound == [key])
        #expect(reset == initial && !settings.hasOverride(for: command))
    }

    /// A saved keyboard assignment survives the first mouse customization and its later reset.
    @Test(.scratchDirectory)
    func modifiedClickRoundTripsAlongsideExistingKeys() throws {
        let suite = try TestScratch.newDefaultsDomain(named: "shortcut-clicks")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let pointer = NavigationShortcuts.allSections
        let copy = WindowShortcuts.copy
        let key = MenuKeyEquivalent("l", [.control, .command])
        func reopen() -> ShortcutBindings {
            ShortcutBindings(defaults: defaults, commands: [pointer, copy])
        }

        reopen().set([key], for: copy)
        reopen().setClick([.command, .shift], for: pointer)
        let customized = reopen()

        #expect(customized.pointerGesture(for: pointer) == .click([.command, .shift]))
        #expect(customized.keys(for: copy) == [key])
        customized.clear(pointer)
        #expect(reopen().pointerGesture(for: pointer) == nil)
        reopen().resetPointerGesture(for: pointer)
        #expect(reopen().pointerGesture(for: pointer) == pointer.pointerDefault)
        #expect(reopen().keys(for: copy) == [key])
    }

    /// A shifted key matches its recorded base character only when its key code explains the delivered character.
    @Test func shiftedKeyCodeMustExplainTheDeliveredCharacter() throws {
        let window = window(dispatching: ShortcutDispatcher(commands: []))
        let modifiers: MenuModifiers = [.command, .shift]
        let code: UInt16 = 41
        let sample = try event(MenuKeyEquivalent(":", modifiers), in: window, keyCode: code)
        let base = try #require(sample.characters(byApplyingModifiers: []))
        let shifted = try #require(sample.characters(byApplyingModifiers: [.shift]))
        let key = MenuKeyEquivalent(base.lowercased(), modifiers)
        let layoutEvent = try event(MenuKeyEquivalent(shifted.lowercased(), modifiers), in: window, keyCode: code)
        let unrelatedEvent = try event(MenuKeyEquivalent("ꟻ", modifiers), in: window, keyCode: code)

        let samePhysicalKey = key.matches(layoutEvent)
        let unrelatedCharacter = key.matches(unrelatedEvent)

        #expect(samePhysicalKey)
        #expect(!unrelatedCharacter)
    }

    /// A message key leaves ordinary text entry and an active input method alone.
    @Test
    func messageKeysDoNotRunWhileTyping() throws {
        let key = MenuKeyEquivalent("r", [])
        let command = ShortcutCommand("test.react", title: .menuTapback, keys: [key], scope: .message)
        let bindings = ShortcutBindings(commands: [command])
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: bindings)
        let window = window(dispatching: dispatcher)
        let editor = MarkedEditor()
        window.contentView = editor
        try #require(window.makeFirstResponder(editor))
        var calls = 0
        dispatcher.register(command, isEnabled: { true }) { calls += 1 }
        let keyEvent = try event(key, in: window)

        window.sendEvent(keyEvent)
        editor.setMarkedText("r", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let composing = editor.hasMarkedText()
        let marked = window.performKeyEquivalent(with: keyEvent)
        let before = calls
        editor.unmarkText()
        window.makeFirstResponder(nil)
        window.sendEvent(keyEvent)

        #expect(composing && marked && editor.markedKeys == 1)
        #expect(before == 0)
        #expect(calls == 1)
    }

    /// Conflicts are refused until a move is confirmed, and forbidden keys never become assignments.
    @Test
    func conflictsAndPlatformKeysAreCheckedBeforeChanges() {
        let from = MenuKeyEquivalent("a", [.command])
        let to = MenuKeyEquivalent("b", [.command])
        let first = ShortcutCommand("test.first", title: .menuCopy, keys: [from], scope: .window)
        let second = ShortcutCommand("test.second", title: .menuPaste, keys: [to], scope: .sidebar)
        let bindings = ShortcutBindings(commands: [first, second])

        let conflict = bindings.set([to], for: first)
        let before = bindings.keys(for: second)
        let reserved = bindings.set([MenuKeyEquivalent(" ", [.command])], for: first)
        let bare = bindings.set([MenuKeyEquivalent("a", [])], for: first)
        let moved = bindings.set([to], for: first, movingConflicts: true)

        #expect(conflict == .conflict([second.id]))
        #expect(before == [to])
        #expect(reserved == .reserved && bare == .modifierRequired)
        #expect(moved == conflict)
        #expect(bindings.keys(for: first) == [to] && bindings.keys(for: second).isEmpty)
    }

    /// Moving ⌘K away from Jump to Conversation must keep ⌘T live.
    @Test(.scratchDirectory)
    func movingOneShortcutKeepsTheOtherAfterRelaunch() throws {
        let suite = try TestScratch.newDefaultsDomain(named: "shortcut-move")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let from = NavigationShortcuts.switcher
        let to = WindowShortcuts.replyInThreadEllipsis
        let settings = ShortcutBindings(defaults: defaults, commands: [from, to])
        let moved = MenuKeyEquivalent("k", [.command])
        let retained = MenuKeyEquivalent("t", [.command])

        #expect(settings.set([moved], for: to) == .conflict([from.id]))
        #expect(settings.keys(for: from) == [moved, retained] && settings.keys(for: to).isEmpty)
        settings.set([moved], for: to, movingConflicts: true)
        let reopened = ShortcutBindings(defaults: defaults, commands: [from, to])
        #expect(reopened.keys(for: from) == [retained] && reopened.keys(for: to) == [moved])
        reopened.set(from.defaultKeys, for: from, movingConflicts: true)
        #expect(reopened.keys(for: from) == [moved, retained] && reopened.keys(for: to).isEmpty)
    }

    /// Application commands clash with Settings and sheet shortcuts that can act in the same windows.
    @Test func applicationCommandsOverlapSettingsAndSheets() throws {
        let app = WindowShortcuts.settings
        let pane = try #require(SearchCallFileShortcuts.settingsPanes.first?.0)
        let sheet = ComposerShortcuts.cancelPrompt
        let settings = ShortcutBindings(commands: [app, pane, sheet])
        let key = MenuKeyEquivalent("j", [.command, .option, .control])

        let assigned = settings.set([key], for: app)
        let paneClash = settings.check([key], for: pane)
        let sheetClash = settings.check([key], for: sheet)

        #expect(assigned == .available)
        #expect(paneClash == .conflict([app.id]))
        #expect(sheetClash == .conflict([app.id]))
    }

    /// Assignments and cleared keys survive reopening a settings database. Retired commands are dropped.
    @Test(.scratchDirectory)
    func overridesPersistAndUnknownCommandsAreDropped() throws {
        let suite = try TestScratch.newDefaultsDomain(named: "shortcuts")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let a = WindowShortcuts.copy
        let b = WindowShortcuts.cut
        let c = WindowShortcuts.paste
        let settings = ShortcutBindings(defaults: defaults, commands: [a, b, c])
        let custom = MenuKeyEquivalent("l", [.control, .command])

        settings.set([custom], for: a)
        settings.set([], for: b)
        settings.set([MenuKeyEquivalent("v", [.control, .command])], for: c)
        let reopened = ShortcutBindings(defaults: defaults, commands: [a, b])
        let restoredAppVersion = ShortcutBindings(defaults: defaults, commands: [a, b, c])

        #expect(reopened.keys(for: a) == [custom])
        #expect(reopened.hasOverride(for: b) && reopened.keys(for: b).isEmpty)
        #expect(reopened.changedCount == 2)
        #expect(!restoredAppVersion.hasOverride(for: c))
    }

    /// A newer version may introduce a default that an existing override already uses.
    @Test(.scratchDirectory)
    func aNewDefaultKeepsAnExistingUserAssignment() throws {
        let suite = try TestScratch.newDefaultsDomain(named: "shortcut-update")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let old = WindowShortcuts.copy
        let key = MenuKeyEquivalent("k", [.option, .control])
        let new = ShortcutCommand("test.added", title: .menuPaste, keys: [key], scope: .window)
        let previous = ShortcutBindings(defaults: defaults, commands: [old])

        previous.set([key], for: old)
        let updated = ShortcutBindings(defaults: defaults, commands: [old, new])
        let afterUpdate = updated.keys(for: old)
        let conflictingDefault = updated.keys(for: new)
        updated.restoreDefaults()

        #expect(afterUpdate == [key])
        #expect(conflictingDefault.isEmpty)
        #expect(updated.keys(for: old) == old.defaultKeys)
        #expect(updated.keys(for: new) == [key])
    }

    /// A choice to clear an unassigned command survives the introduction of a new default.
    @Test(.scratchDirectory, arguments: [false, true])
    func clearingAFormerlyUnboundCommandSurvivesAnUpdate(hadAssignedKey: Bool) throws {
        let suite = try TestScratch.newDefaultsDomain(named: "shortcut-cleared")
        let defaults = try #require(UserDefaults(suiteName: suite))
        let command = ShortcutCommand("test.unbound", title: .menuCopy, keys: [], scope: .window)
        let saved = ShortcutBindings(defaults: defaults, commands: [command])
        let key = MenuKeyEquivalent("j", [.command, .control, .option])
        let updated = ShortcutCommand(command.id, title: .menuCopy, keys: [key], scope: .window)
        if hadAssignedKey { saved.set([key], for: command) }

        saved.clear(command)
        let reopened = ShortcutBindings(defaults: defaults, commands: [updated])
        let deliberateClear = reopened.hasOverride(for: updated) && reopened.keys(for: updated).isEmpty
        reopened.set(updated.defaultKeys, for: updated)

        #expect(deliberateClear)
        #expect(!reopened.hasOverride(for: updated))
        #expect(reopened.keys(for: updated) == [key])
    }

    /// Restore Defaults discards every assignment in a mixed set of edits and clears.
    @Test
    func restoreMatchesAFreshInstallAfterFiftyChanges() {
        let commands = ShortcutRegistry.commands
        let settings = ShortcutBindings(commands: commands)
        let fresh = ShortcutBindings(commands: commands)
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        var state = 73

        for _ in 0..<50 {
            state = (state * 1_103 + 12_345) % 65_521
            guard let command = commands.dropFirst(state % commands.count).first,
                  let letter = letters.dropFirst(state % letters.count).first else { continue }
            let key = MenuKeyEquivalent(String(letter), [.control, .option, .shift, .command])
            settings.set(state.isMultiple(of: 3) ? [] : [key], for: command, movingConflicts: true)
        }
        let changes = settings.changedCount
        settings.restoreDefaults()

        #expect(changes > 0)
        #expect(settings.changedCount == 0)
        for command in commands {
            #expect(settings.keys(for: command) == fresh.keys(for: command), "\(command.id)")
        }
    }

    /// The built menu and the panel follow the live assignments used by Settings.
    @Test
    func openMenuAndPanelFollowAnAssignment() throws {
        let command = WindowShortcuts.fabricHelp
        let bindings = ShortcutBindings()
        let menu = MainMenuBuilder.build(bindings: bindings)
        let item = try #require(MainMenuTests.items(of: menu.menu).first { $0.representedObject as? String == command.id })
        let new = MenuKeyEquivalent("l", [.control, .command])

        bindings.set([new], for: command)
        let assignedMenu = MenuKeyEquivalent(of: item)
        let assignedPanel = ShortcutCatalog.panelRows(bindings: bindings).first { $0.id == "slack.98" }
        bindings.set([], for: command)
        let clearedMenu = MenuKeyEquivalent(of: item)
        let clearedPanel = ShortcutCatalog.panelRows(bindings: bindings).first { $0.id == "slack.98" }
        bindings.restoreDefaults()

        #expect(assignedMenu == new)
        #expect(assignedPanel?.keys == ShortcutCatalog.keyLabels([new]))
        #expect(clearedMenu == nil)
        #expect(clearedPanel?.keys == ShortcutCatalog.keyLabels([]))
        #expect(MenuKeyEquivalent(of: item) == command.defaultKeys.first)
    }

    /// Each command's menu, Help row and Settings presentation follow assignment, clear and restore. The menu's keys are
    /// the ones its items answer: a shown item's, and a hidden item's that carries a further key (A147).
    @Test func everyCommandProjectsItsCurrentBinding() {
        let bindings = ShortcutBindings()
        let menu = MainMenuBuilder.build(bindings: bindings)
        let commands = ShortcutRegistry.commands
        let items = Dictionary(grouping: MainMenuTests.items(of: menu.menu)) { item in
            item.representedObject as? String ?? ""
        }
        let key = MenuKeyEquivalent("ꟻ", [.command, .option, .control])
        var missing: [String] = []

        for command in commands {
            let menuKeys = {
                items[command.id, default: []].filter { !$0.isHidden || $0.allowsKeyEquivalentWhenHidden }.compactMap(MenuKeyEquivalent.init(of:))
            }
            let bound = bindings.set([key], for: command)
            let panel = ShortcutCatalog.panelRows(bindings: bindings, commands: [command])
            let rowIDs = command.helpRows.isEmpty ? [command.id] : command.helpRows.map { "slack.\($0)" }
            let settings = ShortcutCatalog.assignment(for: command, bindings: bindings)
            let compatibilityAlias = command.id == WindowShortcuts.mentionsFilter.id
            if bound != .available || menuKeys() != (compatibilityAlias ? [] : [key]) || settings.current != key.display || !settings.customized {
                missing.append(command.id)
            }
            if compatibilityAlias ? !panel.isEmpty : rowIDs.contains(where: { id in !panel.contains { $0.id == id && $0.keys == settings.current } }) {
                missing.append(command.id + " in Help")
            }
            bindings.clear(command)
            let cleared = ShortcutCatalog.assignment(for: command, bindings: bindings)
            let clearedPanel = ShortcutCatalog.panelRows(bindings: bindings, commands: [command])
            let clearedRows = clearedPanel.filter { rowIDs.contains($0.id) }
            let unassigned = ShortcutCatalog.keyLabels([])
            if !menuKeys().isEmpty || !cleared.customized || cleared.current != unassigned
                || clearedRows.contains(where: { $0.keys != unassigned })
                || clearedRows.count != command.helpRows.count
            {
                missing.append(command.id + " after clearing")
            }

            bindings.restoreDefaults()
            let restored = ShortcutCatalog.assignment(for: command, bindings: bindings)
            let defaultMenu = command.defaultKeys.filter { !$0.modifiers.isEmpty }
            let restoredRows = ShortcutCatalog.panelRows(bindings: bindings, commands: [command]).filter { rowIDs.contains($0.id) }
            let restoredCount = command.helpRows.isEmpty && restored.current != unassigned ? 1 : command.helpRows.count
            if restored.customized || restored.current != restored.defaults || menuKeys() != defaultMenu
                || restoredRows.count != restoredCount || restoredRows.contains(where: { $0.keys != restored.current })
            {
                missing.append(command.id + " after restoring")
            }
        }

        #expect(missing.isEmpty, "Commands without matching shortcut presentations: \(missing)")
    }

    /// A real AppKit window kept off-screen.
    private func window(dispatching dispatcher: ShortcutDispatcher) -> ShellWindow {
        ShellWindow(size: ShellWindow.minimumSize, shortcuts: dispatcher)
    }

    /// A test editor that records keys reaching AppKit's marked-text client.
    private final class MarkedEditor: NSTextView {
        /// Keys delivered while a marked range owns the keyboard.
        private(set) var markedKeys = 0

        /// Counts keys without forwarding them to the system input service.
        override func keyDown(with event: NSEvent) {
            if hasMarkedText() { markedKeys += 1 }
        }
    }

    /// A key event made in the test process.
    private func event(_ key: MenuKeyEquivalent, in window: NSWindow, keyCode: UInt16 = 0) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.key, charactersIgnoringModifiers: key.key,
            isARepeat: false, keyCode: keyCode))
    }
}
