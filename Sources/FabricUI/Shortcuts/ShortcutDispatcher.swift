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

extension ShortcutWindowDispatching where Self: NSWindow {
    /// Whether the focused input method has any unfinished text.
    package var isComposing: Bool {
        (firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
    }

    /// Whether another window above this one has the keyboard.
    package var isUnderSheet: Bool {
        attachedSheet != nil
    }

    /// Routes the event with the current text and sheet focus.
    package func takesRegisteredShortcut(_ event: NSEvent) -> Bool {
        shortcuts.handle(
            event, textHasFocus: firstResponder is any NSTextInputClient,
            hasMarkedText: isComposing, windowUnderSheet: isUnderSheet) == .handled
    }
}

/// Whether holding a shortcut may invoke the same command again.
nonisolated package enum ShortcutRepetition: Sendable, Equatable {
    /// Holding a key repeats the action.
    case repeats
    /// Each action needs a separate key press.
    case singlePress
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
        /// Whether a held key may invoke this command again.
        let repetition: ShortcutRepetition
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
        isEnabled: @escaping () -> Bool, repetition: ShortcutRepetition = .repeats, perform: @escaping () -> Void
    ) {
        handlers[command.id] = Handler(isInScope: isInScope, isEnabled: isEnabled, repetition: repetition, perform: perform)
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

    /// Whether `event` is a function key, F1 to F35: no typing, so with text focused it still reaches its command, as in
    /// Slack (the lead's decision of 2026-11-23: F1 and F6 work from the message box). Marked text still keeps every key.
    package static func isFunctionKey(_ event: NSEvent) -> Bool {
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else {
            return false
        }
        return (UInt32(NSF1FunctionKey)...UInt32(NSF35FunctionKey)).contains(scalar.value)
    }

    /// Handles a matching key in scope. An unavailable command still owns its key.
    package func handle(
        _ event: NSEvent, textHasFocus: Bool, hasMarkedText: Bool, windowUnderSheet: Bool
    ) -> KeyEquivalentAnswer {
        guard event.type == .keyDown, !hasMarkedText, !windowUnderSheet else { return .notHandled }
        let modifiers = MenuModifiers(event.modifierFlags)
        guard !textHasFocus || !modifiers.isEmpty || Self.isFunctionKey(event) else { return .notHandled }
        for command in commands {
            guard let handler = handlers[command.id], bindings.keys(for: command).contains(where: { $0.matches(event) }),
                  handler.isInScope() else { continue }
            if handler.isEnabled(), !event.isARepeat || handler.repetition == .repeats {
                handler.perform()
            }
            return .handled
        }
        return .notHandled
    }
}
