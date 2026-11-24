package import AppKit
internal import FabricComponents
internal import SwiftUI

/// A sheet button's command, availability and action for the current form state.
@MainActor
package struct SheetShortcutAction {
    /// The command exposed in Keyboard Shortcuts.
    let command: ShortcutCommand
    /// Whether the corresponding button can be pressed.
    let enabled: Bool
    /// The same action used by the button.
    let perform: () -> Void

    /// Creates a shortcut from the visible button's enabled state and action.
    init(_ command: ShortcutCommand, enabled: Bool = true, perform: @escaping () -> Void) {
        self.command = command
        self.enabled = enabled
        self.perform = perform
    }
}

/// Connects a hosted sheet's controls to the window's native keyboard scope.
struct FormSheetShortcutHost: View {
    /// The commands of the displayed form.
    let actions: [SheetShortcutAction]
    /// The assignments used by this form and its window.
    var bindings: ShortcutBindings = .shared

    /// Keeps the keyboard scope in place as the form's controls change.
    var body: some View {
        NativeFormControl<FormSheetKeyView>(make: { FormSheetKeyView(frame: .zero, bindings: bindings) }, update: { $0.show(actions) })
    }
}

/// The AppKit shortcut target for a SwiftUI-managed sheet window.
final class FormSheetKeyView: KeyViewLeaf, ShortcutWindowDispatching {
    /// The dispatcher for the displayed sheet only.
    let shortcuts: ShortcutDispatcher
    /// The commands currently registered by the visible controls.
    private var commands: [ShortcutCommand] = []

    /// The local AppKit window whose content owns this adapter.
    private var host: NSWindow? { FormKit.window(of: self) }

    /// Hosts the form over its current assignments.
    init(frame: NSRect, bindings: ShortcutBindings = .shared) {
        shortcuts = ShortcutDispatcher(bindings: bindings)
        super.init(frame: frame)
    }

    /// Forms create their adapter in code.
    required init?(coder: NSCoder) { nil }

    /// Whether the active input method still owns the marked range.
    var isComposing: Bool {
        (host?.firstResponder as? any NSTextInputClient)?.hasMarkedText() == true
    }

    /// Whether another sheet overlays this form.
    var isUnderSheet: Bool {
        host?.attachedSheet != nil
    }

    /// Registers the current state and withdraws controls that left the form.
    func show(_ actions: [SheetShortcutAction]) {
        for command in commands {
            shortcuts.unregister(command)
        }
        commands = actions.map(\.command)
        for action in actions {
            shortcuts.register(action.command, isEnabled: { action.enabled }, repetition: .singlePress, perform: action.perform)
        }
    }

    /// Routes a key into the sheet that currently owns the keyboard.
    func route(_ event: NSEvent, in window: NSWindow) -> Bool {
        !isHiddenOrHasHiddenAncestor && shortcuts.handle(
            event, textHasFocus: window.firstResponder is any NSTextInputClient,
            hasMarkedText: isComposing, windowUnderSheet: isUnderSheet
        ) == .handled
    }

    /// Routes the equivalent before falling back to ordinary AppKit handling.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let host, route(event, in: host) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Whether this adapter contains the named command.
    func hasCommand(_ id: String) -> Bool {
        commands.contains { $0.id == id }
    }

    /// The first visible form adapter that meets the predicate.
    static func first(in view: NSView?, where matches: (FormSheetKeyView) -> Bool) -> FormSheetKeyView? {
        guard let view, !view.isHidden else { return nil }
        if let target = view as? FormSheetKeyView, matches(target) { return target }
        for subview in view.subviews {
            if let target = first(in: subview, where: matches) { return target }
        }
        return nil
    }
}

/// Looks up the keyboard commands of the active form, including SwiftUI-hosted sheets.
extension NSWindow {
    /// The menu target for this command, including inline controls hosted by SwiftUI.
    package func shortcutTarget(for id: String) -> (any ShortcutWindowDispatching)? {
        if let adapter = FormSheetKeyView.first(in: contentView, where: { $0.hasCommand(id) }) { return adapter }
        return self as? any ShortcutWindowDispatching
    }

    /// Handles keys delivered through NSApplication before menu matching can take them.
    package func takeHostedFormShortcut(_ event: NSEvent) -> Bool {
        FormSheetKeyView.first(in: contentView, where: { $0.route(event, in: self) }) != nil
    }
}
