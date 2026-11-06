import AppKit

/// The opt-in platform suite drives the real window server.
@MainActor
enum GlassChecks {
    /// Shows a window.
    static func show(_ window: NSWindow) { window.orderFront(nil) }
}
