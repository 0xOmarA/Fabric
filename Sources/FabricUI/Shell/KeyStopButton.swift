package import AppKit

/// A button of the main window that joins the key-view loop as AppKit's buttons do, only with Keyboard Navigation on
/// (DESIGN.md 3.0, 3.32.5), reading the setting from its window (`ShellWindow.keyboardNavigation`) rather than from the
/// Mac: the loop, Tab and F6's first stops then follow one value the window holds, which a test sets, so a check of the
/// loop never depends on the Mac it runs on. The window's buttons (the rail's tiles, the toolbar band's, the list
/// header's, the conversation header's and its tabs, the right card's headers, the composer's and the transcript's) are
/// these.
///
/// Every one shows the pointing hand where a click on it acts (`PointerHand`), so every control built on it does.
///
/// ```swift
/// let star = KeyStopButton()
/// window.keyboardNavigation = { true }   // the star now joins the loop
/// ```
package class KeyStopButton: NSButton {
    /// The pointing hand while the pointer is over the enabled button where a click reaches it.
    package let pointerHand = PointerHand()

    /// A button with its hand.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pointerHand.install(on: self)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A stop of the key-view loop while it is enabled, drawn and takes focus, and Keyboard Navigation is on.
    override package var canBecomeKeyView: Bool {
        isEnabled && !isHiddenOrHasHiddenAncestor && acceptsFirstResponder && ShellWindow.keyboardNavigation(for: self)
    }
}
