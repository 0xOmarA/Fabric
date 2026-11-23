import AppKit
import FabricUI
import Testing

/// A hidden window that delivers keys to a composer control through the registry.
@MainActor
struct ComposerShortcutActionWindow {
    /// The window receiving the simulated keys.
    let window: ShellWindow
    /// The test's local assignments.
    let bindings: ShortcutBindings

    /// Installs the control's actions under the window's normal dispatcher.
    init(view: NSView, commands: [ShortcutCommand], bindings: ShortcutBindings? = nil, isInScope: @escaping () -> Bool,
         action: @escaping (ShortcutCommand) -> (() -> Void)?) {
        let localBindings = bindings ?? ShortcutBindings(commands: commands)
        let dispatcher = ShortcutDispatcher(commands: commands, bindings: localBindings)
        for command in commands {
            dispatcher.register(command, isInScope: isInScope, isEnabled: { action(command) != nil }, perform: { action(command)?() })
        }
        self.bindings = localBindings
        window = ShellWindow(size: ShellWindow.minimumSize, movementLog: nil, shortcuts: dispatcher)
        window.isReleasedWhenClosed = false
        window.contentView = view
    }

    /// Whether the field or its field editor owns the window's focus.
    func focuses(_ field: NSTextField) -> Bool {
        guard let responder = window.firstResponder else { return false }
        return responder === field || responder === field.currentEditor()
    }

    /// Presses an assigned key and verifies that clearing the assignment removes it.
    func press(_ command: ShortcutCommand) throws -> Bool {
        let key = MenuKeyEquivalent("j", [.command, .option, .control])
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.key, charactersIgnoringModifiers: key.key, isARepeat: false, keyCode: 38))
        #expect(bindings.set([key], for: command) == .available)
        let handled = window.performKeyEquivalent(with: event)
        #expect(bindings.set([], for: command) == .available)
        #expect(!window.performKeyEquivalent(with: event))
        return handled
    }
}
