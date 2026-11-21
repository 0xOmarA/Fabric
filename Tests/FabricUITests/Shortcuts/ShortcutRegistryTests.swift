import AppKit
import FabricStrings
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

    /// A key event made in the test process.
    private func event(_ key: MenuKeyEquivalent) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0,
            windowNumber: 0, context: nil, characters: key.key, charactersIgnoringModifiers: key.key,
            isARepeat: false, keyCode: 0))
    }
}
