package import AppKit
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

/// Connects a hosted sheet's controls to the window's shortcut path.
struct FormSheetShortcutHost: NSViewRepresentable {
    /// The commands of the currently displayed form.
    let actions: [SheetShortcutAction]

    /// Makes an adapter in the same AppKit view tree as the SwiftUI sheet.
    func makeNSView(context: Context) -> FormSheetKeyView {
        FormSheetKeyView(frame: .zero)
    }

    /// Updates the adapter when the form replaces its state or controls.
    func updateNSView(_ view: FormSheetKeyView, context: Context) {
        view.show(actions)
    }
}

/// The AppKit shortcut target for a SwiftUI-managed sheet window.
final class FormSheetKeyView: NSView, ShortcutWindowDispatching {
    /// The dispatcher for the displayed sheet only.
    let shortcuts = ShortcutDispatcher()
    /// The commands currently registered by the visible controls.
    private var commands: [ShortcutCommand] = []

    /// The local AppKit window whose content owns this adapter.
    private var host: NSWindow? {
        NSApp.windows.first { window in window.contentView.map { isDescendant(of: $0) } ?? false }
    }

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

    /// The visible adapter in a SwiftUI-owned window, if that window has registered sheet actions.
    static func adapter(in view: NSView?) -> FormSheetKeyView? {
        guard let view, !view.isHidden else { return nil }
        if let target = view as? FormSheetKeyView, !target.commands.isEmpty { return target }
        return view.subviews.lazy.compactMap { adapter(in: $0) }.first
    }
}

/// Looks up the keyboard commands of the active form, including SwiftUI-hosted sheets.
extension NSWindow {
    /// The scope target for the application's menu in this window.
    package var shortcutTarget: (any ShortcutWindowDispatching)? {
        if let adapter = FormSheetKeyView.adapter(in: contentView) { return adapter }
        return self as? any ShortcutWindowDispatching
    }

    /// Handles keys delivered through NSApplication before menu matching can take them.
    package func takeHostedFormShortcut(_ event: NSEvent) -> Bool {
        FormSheetKeyView.adapter(in: contentView)?.route(event, in: self) == true
    }
}
