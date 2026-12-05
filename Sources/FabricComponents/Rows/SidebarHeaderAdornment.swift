package import AppKit

/// An image view that takes no clicks, so they reach the view below it (the space menu's chevron over its button).
package final class ClickThroughImageView: NSImageView {
    /// Never the view hit.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The list pane's root view: it tells the list when it is about to move into a window, so the list follows that
/// window's key state.
package final class ListPaneView: NSView {
    /// Told with the new window, if any.
    package var onWindow: (NSWindow?) -> Void = { _ in }

    /// Reports the window the view moves into.
    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        onWindow(newWindow)
    }
}
