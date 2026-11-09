import AppKit

/// The Help window.
@MainActor
enum Help {
    /// Shows it.
    static func open(_ controller: NSWindowController) {
        controller.showWindow(nil)
    }
}
