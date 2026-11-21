package import AppKit

/// The window whose registered commands the menu bar can invoke.
@MainActor
package protocol ShortcutWindowDispatching: AnyObject {
    /// The commands supplied by this window.
    var shortcuts: ShortcutDispatcher { get }
    /// Whether an input method has unfinished text.
    var isComposing: Bool { get }
    /// Whether a sheet is taking input.
    var isUnderSheet: Bool { get }
}

/// Routes a registered command through one availability check for both key and menu invocations.
@MainActor
package final class ShortcutDispatcher {
    /// One window's implementation of a command.
    private struct Handler {
        /// Whether the focus is in the command's region.
        let isInScope: () -> Bool
        /// Whether the same action is enabled in this context.
        let isEnabled: () -> Bool
        /// The action used by the corresponding control.
        let perform: () -> Void
    }

    /// The commands its window has registered.
    private var handlers: [String: Handler] = [:]
    /// The registry used by this window.
    private let commands: [ShortcutCommand]
    /// The current local keyboard assignments.
    private let bindings: ShortcutBindings

    /// Creates a dispatcher with the app registry.
    package init(commands: [ShortcutCommand] = ShortcutRegistry.commands, bindings: ShortcutBindings = .shared) {
        self.commands = commands
        self.bindings = bindings
    }

    /// Supplies a window's handler for one registered command.
    package func register(
        _ command: ShortcutCommand, isInScope: @escaping () -> Bool = { true },
        isEnabled: @escaping () -> Bool, perform: @escaping () -> Void
    ) {
        handlers[command.id] = Handler(isInScope: isInScope, isEnabled: isEnabled, perform: perform)
    }

    /// Removes a handler when its view or action owner goes away.
    package func unregister(_ command: ShortcutCommand) {
        handlers[command.id] = nil
    }

    /// Whether the current window can invoke a registered command from its menu.
    package func canPerform(_ id: String) -> Bool {
        guard let handler = handlers[id] else { return false }
        return handler.isInScope() && handler.isEnabled()
    }

    /// Invokes the same command as a key press, after rechecking availability.
    @discardableResult
    package func perform(_ id: String) -> Bool {
        guard canPerform(id), let handler = handlers[id] else { return false }
        handler.perform()
        return true
    }

    /// Handles a matching key in scope. An unavailable command still owns its key.
    package func handle(
        _ event: NSEvent, textHasFocus: Bool, hasMarkedText: Bool, windowUnderSheet: Bool
    ) -> KeyEquivalentAnswer {
        guard event.type == .keyDown, !hasMarkedText, !windowUnderSheet else { return .notHandled }
        let modifiers = MenuModifiers(event.modifierFlags)
        guard !textHasFocus || !modifiers.isEmpty else { return .notHandled }
        for command in commands {
            guard let handler = handlers[command.id], bindings.keys(for: command).contains(where: { $0.matches(event) }),
                  handler.isInScope() else { continue }
            if handler.isEnabled() {
                handler.perform()
            }
            return .handled
        }
        return .notHandled
    }
}
