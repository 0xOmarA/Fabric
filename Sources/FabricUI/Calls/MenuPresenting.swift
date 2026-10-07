package import AppKit

/// Where a menu opens when its button is pressed.
///
/// Showing a menu runs the system's menu tracking loop until the user picks or dismisses, so the call window
/// reaches it through this protocol and a test substitutes a recorder that returns at once.
package protocol MenuPresenting {
    /// Opens `menu` below `anchor`.
    func show(_ menu: NSMenu, below anchor: NSView)
}

/// The system's pop-up menu.
package struct PopUpMenuPresenter: MenuPresenting {
    /// A presenter that opens menus on screen.
    package init() {}

    /// Pops the menu up at the lower left corner of `anchor`.
    package func show(_ menu: NSMenu, below anchor: NSView) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
    }
}
