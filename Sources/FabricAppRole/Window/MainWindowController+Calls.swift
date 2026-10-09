internal import FabricUI

/// The Room menu's call commands and Window › Call Window (ES 1.6.1, 1.8.8).
extension MainWindowController {
    /// Whether the call command `command` applies now.
    func canPerformCall(_ command: MenuCommand) -> Bool {
        false
    }

    /// Carries out the call command `command`.
    func performCall(_ command: MenuCommand) {}
}
