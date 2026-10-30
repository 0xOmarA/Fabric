package import AppKit

/// The responder that performs and validates every Fabric menu command (ES 1.8.8). The composition root installs it
/// where AppKit looks for actions after the focused view and the window, as the main window's delegate, so every
/// Fabric item is reachable whatever has focus.
///
/// ```swift
/// let commands = MenuCommandResponder(handler: windowController)
/// window.delegate = commands
/// ```
package final class MenuCommandResponder: NSResponder, NSMenuItemValidation, NSWindowDelegate {
    /// Who carries the commands out.
    package weak var handler: (any MenuCommandHandling)?
    /// What the window does as it closes: the shown account's composers let go of their rooms, so typing stops
    /// (ES 1.8.6 rule 11).
    package var closing: @MainActor () -> Void = {}

    /// A responder sending commands to `handler`.
    package init(handler: any MenuCommandHandling) {
        self.handler = handler
        super.init()
    }

    /// Responders are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The window is closing.
    package func windowWillClose(_ notification: Notification) {
        closing()
    }

    /// Performs the Fabric command the sender carries.
    @objc package func performFabricCommand(_ sender: Any?) {
        guard let command = Self.command(of: sender) else {
            return
        }
        handler?.perform(command)
    }

    /// Enables a Fabric item when its command applies now.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(performFabricCommand(_:)) else {
            return true
        }
        guard let command = Self.command(of: menuItem), let handler else {
            return false
        }
        return handler.canPerform(command)
    }

    /// The command a menu item carries.
    package static func command(of sender: Any?) -> MenuCommand? {
        ((sender as? NSMenuItem)?.representedObject as? MenuCommandBox)?.command
    }
}
