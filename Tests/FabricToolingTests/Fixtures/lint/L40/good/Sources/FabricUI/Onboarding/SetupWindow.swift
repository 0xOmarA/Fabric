import AppKit

/// A window controller that overrides `showWindow(_:)`: the declaration is not a call, its body is.
@MainActor
final class SetupWindow: NSWindowController {
    /// Shows the setup window.
    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
    }
}
