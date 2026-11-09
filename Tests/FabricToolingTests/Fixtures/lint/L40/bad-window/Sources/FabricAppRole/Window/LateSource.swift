import AppKit

/// Opens windows of an account without its scope.
@MainActor
enum LateSource {
    /// Shows the source window.
    static func show(_ controller: NSWindowController, _ panel: NSPanel) {
        controller.showWindow(nil)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFront(nil)
        panel.orderFrontRegardless()
        panel.orderWindow(.above, relativeTo: 0)
    }
}
