internal import AppKit

/// FabricUI's unsafe island for the key-view loop (BB 1.6): AppKit declares a view's `nextKeyView` as an `assign`
/// property, imported as `unowned(unsafe)`, and has no safe API that sets it. `KeyViewLoop` links the window's stops in
/// DESIGN.md 3.32.5's order through these two calls, and reads a link back through the first.
///
/// Safety: both calls take views their caller holds for the length of the call and keep no reference. The link is
/// AppKit's own: it keeps each link's reverse (`previousKeyView`) and takes a view out of the loop when the view is
/// deallocated, so a link never names a freed view; `KeyViewLoop` also clears the link of every view that is no longer
/// one of the window's stops each time the window relinks its loop.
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
