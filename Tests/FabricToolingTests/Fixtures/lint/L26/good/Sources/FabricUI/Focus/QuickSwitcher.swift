import AppKit

/// Production code puts its panels on screen; L26 judges only test code.
@MainActor
enum QuickSwitcher {
    /// Shows the panel.
    static func show(_ panel: NSPanel) {
        panel.makeKeyAndOrderFront(nil)
    }
}
