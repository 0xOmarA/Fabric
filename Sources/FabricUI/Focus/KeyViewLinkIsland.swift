internal import AppKit

/// FabricUI's unsafe island for the key-view loop (BB 1.6): AppKit declares a view's `nextKeyView` as an `assign`
/// property, imported as `unowned(unsafe)`, and has no safe API that sets it. `KeyViewLoop` links the window's stops in
/// DESIGN.md 3.32.5's order through these two calls, and reads a link back through the first.
enum KeyViewLinkIsland {
    /// `view.nextKeyView`.
    static func next(of view: NSView) -> NSView? {
        unsafe view.nextKeyView
    }

    /// Sets `view.nextKeyView` to `next`.
    static func link(_ view: NSView, to next: NSView?) {
        unsafe view.nextKeyView = next
    }
}
