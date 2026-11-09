import AppKit

/// Outside the app role and FabricUI, L40 judges nothing.
@MainActor
enum Probe {
    /// Shows a window.
    static func show(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
    }
}
