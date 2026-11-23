import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// Message shortcuts enter through the window and reuse the message menu's current permissions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageShortcutTests {
    /// A key and the row action it names.
    struct Press: Sendable {
        /// The characters AppKit sees.
        let characters: String
        /// The virtual key code.
        let code: UInt16
        /// The event's modifiers.
        let modifiers: NSEvent.ModifierFlags
        /// The action on the selected message.
        let action: TimelineRowAction

        /// A keystroke on a message.
        init(_ characters: String, _ code: UInt16, _ action: TimelineRowAction, modifiers: NSEvent.ModifierFlags = []) {
            self.characters = characters
            self.code = code
            self.modifiers = modifiers
            self.action = action
        }
    }

    /// A non-text responder that stays in the window's key view loop.
    private final class OtherFocus: NSView {
        /// The focus test can move the keyboard here on every Mac.
        override var acceptsFirstResponder: Bool { true }
    }

    /// The focused-message keys backed by existing menu actions.
    nonisolated static let messageKeys: [Press] = [
        Press("e", 14, .edit),
        Press("r", 15, .react),
        Press("t", 17, .replyInThread),
        Press("\u{f703}", 124, .replyInThread, modifiers: [.function, .numericPad]),
        Press("f", 3, .forward),
        Press("p", 35, .pin),
        Press("l", 37, .copyLink),
        Press("c", 8, .copy, modifiers: [.command]),
        Press("\\", 42, .react, modifiers: [.command, .shift]),
        Press("\u{7f}", 51, .delete),
    ]

    /// Sends a key only to the test window.
    static func send(_ key: Press, to window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: key.modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code))
        if key.modifiers.contains(.command) {
            _ = window.performKeyEquivalent(with: event)
        } else {
            window.sendEvent(event)
        }
    }

    /// The test timeline contains both edit-eligible and ineligible messages.
    static func transcript(bindings: ShortcutBindings = .shared) async throws -> TimelineWindow {
        let store = try await ListsStore.make()
        let room = MessageContextMenuTests.room
        try await store.join(room, name: "Shortcuts", members: [ListsStore.alice, ListsStore.bob])
        let rules = ListsMessage(
            "$shortcut-rules", in: room, from: ListsStore.alice, type: "m.room.power_levels",
            content: #"{"events":{"m.room.pinned_events":0,"m.room.redaction":0}}"#, at: 1_700_000_100_000, stateKey: "")
        try await store.sync(MessageContextMenuTests.events(), state: [rules])
        let shell = ShellWindow(size: TimelineWindow.size, shortcuts: ShortcutDispatcher(bindings: bindings))
        let window = TimelineWindow(store: store, host: shell)
        TimelineViewController.registerMessageShortcuts(in: shell.shortcuts) { [weak shell, weak timeline = window.timeline] in
            guard let timeline, shell?.firstResponder === timeline.table else {
                return nil
            }
            return timeline
        }
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused && window.timeline.roomRulesRead }
        return window
    }

    /// Focuses the table and selects the named message.
    static func focus(_ message: String, in window: TimelineWindow) throws -> TimelineRowID {
        let selected = MessageContextMenuTests.row(message)
        let table = window.timeline.table
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == selected })
        try #require(window.window.makeFirstResponder(table))
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        return selected
    }

    /// Each single-key shortcut acts once on the selected message without scrolling the transcript.
    @Test(arguments: messageKeys) func aShortcutActsOnTheFocusedMessage(_ key: Press) async throws {
        // Arrange
        let window = try await Self.transcript()
        let selected = try Self.focus("$mine", in: window)
        let table = window.timeline.table
        let origin = table.enclosingScrollView?.contentView.bounds.origin

        // Act
        try Self.send(key, to: window.window)
        let performed = window.actions.performed
        let newOrigin = table.enclosingScrollView?.contentView.bounds.origin
        window.close()
        await window.store.release()

        // Assert
        #expect(performed == [PerformedAction(action: key.action, row: selected)])
        #expect(origin == newOrigin)
    }

    /// Edit and Delete stay disabled on another sender's message.
    @Test func aShortcutRespectsTheRowMenuPermissions() async throws {
        // Arrange
        let window = try await Self.transcript()
        _ = try Self.focus("$linked", in: window)

        // Act
        try Self.send(Press("e", 14, .edit), to: window.window)
        try Self.send(Press("\u{7f}", 51, .delete), to: window.window)
        let performed = window.actions.performed
        window.close()
        await window.store.release()

        // Assert
        #expect(performed.isEmpty)
    }

    /// A selected message cannot take a key typed into a different responder.
    @Test func typingInATextViewDoesNotActOnASelectedMessage() async throws {
        // Arrange
        let window = try await Self.transcript()
        _ = try Self.focus("$mine", in: window)
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 60, height: 20))
        window.window.contentView?.addSubview(field)
        try #require(window.window.makeFirstResponder(field))

        // Act
        try Self.send(Press("e", 14, .edit), to: window.window)
        let performed = window.actions.performed
        let typed = field.string
        window.close()
        await window.store.release()

        // Assert
        #expect(performed.isEmpty)
        #expect(typed == "e")
    }

    /// The window protects text entry even if a handler advertises an overly broad scope.
    @Test func aTextInputKeepsAReboundPlainKey() throws {
        // Arrange
        let command = MessageShortcuts.edit
        let bindings = ShortcutBindings(commands: [command])
        let changed = bindings.set([MenuKeyEquivalent("k", [])], for: command)
        let dispatcher = ShortcutDispatcher(commands: [command], bindings: bindings)
        let window = ShellWindow(size: TimelineWindow.size, shortcuts: dispatcher)
        window.isReleasedWhenClosed = false
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 60, height: 20))
        let content = NSView(frame: CGRect(origin: .zero, size: TimelineWindow.size))
        content.addSubview(field)
        window.contentView = content
        try #require(window.makeFirstResponder(field))
        var edits = 0
        dispatcher.register(command, isEnabled: { true }, perform: { edits += 1 })

        // Act
        try Self.send(Press("k", 40, .edit), to: window)
        let typed = field.string
        window.close()

        // Assert
        #expect(changed == .available)
        #expect(edits == 0 && typed == "k")
    }

    /// A retained selection does not receive commands when another non-text control has the keyboard.
    @Test func aSelectionOutsideTheKeyboardScopeDoesNotAct() async throws {
        // Arrange
        let window = try await Self.transcript()
        _ = try Self.focus("$mine", in: window)
        let control = OtherFocus(frame: .zero)
        window.window.contentView?.addSubview(control)
        try #require(window.window.makeFirstResponder(control))

        // Act
        _ = try AppKitBeeps.expecting { try Self.send(Press("e", 14, .edit), to: window.window) }
        let performed = window.actions.performed
        window.close()
        await window.store.release()

        // Assert
        #expect(performed.isEmpty)
    }

    /// The menu uses the assigned key, then clears its hint when the command is unbound.
    @Test func menuKeysFollowTheCurrentMessageBinding() throws {
        // Arrange
        let command = MessageShortcuts.edit
        let bindings = ShortcutBindings()
        let menu = MainMenuBuilder.build(bindings: bindings)
        let item = { menu.menu(.conversation)?.items.first { $0.representedObject as? String == command.id } }
        let custom = MenuKeyEquivalent("y", [.command, .control, .option])

        // Act
        let changed = bindings.set([custom], for: command)
        let newKey = item().flatMap(MenuKeyEquivalent.init(of:))
        let shown = item()?.isHidden == false
        let cleared = bindings.set([], for: command)
        let noKey = item().flatMap(MenuKeyEquivalent.init(of:))
        let hidden = item()?.isHidden ?? true

        // Assert
        #expect(changed == .available && cleared == .available)
        #expect(newKey == custom && shown)
        #expect(noKey == nil && hidden)
    }

    /// A rebound plain key works only at a message. Clearing and resetting use the same dispatch path.
    @Test func rebindingReplacesTheOldKeyAndKeepsTheTextScope() async throws {
        // Arrange
        let bindings = ShortcutBindings()
        let window = try await Self.transcript(bindings: bindings)
        let selected = try Self.focus("$mine", in: window)
        let command = MessageShortcuts.edit
        let custom = Press("k", 40, .edit)
        let original = Press("e", 14, .edit)
        let field = NSTextView(frame: CGRect(x: 0, y: 0, width: 60, height: 20))
        window.window.contentView?.addSubview(field)

        // Act
        let changed = bindings.set([MenuKeyEquivalent("k", [])], for: command)
        _ = try AppKitBeeps.expecting { try Self.send(original, to: window.window) }
        try Self.send(custom, to: window.window)
        try #require(window.window.makeFirstResponder(field))
        try Self.send(custom, to: window.window)
        let typed = field.string
        _ = try Self.focus("$mine", in: window)
        let cleared = bindings.set([], for: command)
        _ = try AppKitBeeps.expecting {
            try Self.send(custom, to: window.window)
            try Self.send(original, to: window.window)
        }
        bindings.restoreDefaults()
        try Self.send(original, to: window.window)
        let performed = window.actions.performed
        window.close()
        await window.store.release()

        // Assert
        #expect(changed == .available && cleared == .available)
        #expect(typed == "k")
        #expect(performed == Array(repeating: PerformedAction(action: .edit, row: selected), count: 2))
    }

}
