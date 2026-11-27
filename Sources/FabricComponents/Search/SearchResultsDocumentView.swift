public import AppKit

/// The native keyboard and pointer surface of a scrollable results document.
open class SearchResultsDocumentView: NSView {
    /// A native interaction the page resolves against its current results.
    package enum Command: Equatable {
        /// Selects the previous result.
        case previous
        /// Selects the next result.
        case next
        /// Opens the selected result.
        case commit
        /// Closes the topmost transient surface or leaves the page.
        case cancel
        /// Pressing empty space dismisses any overlaid menu.
        case background
    }

    /// The page receives the command while retaining its model and selection.
    package var command: (Command) -> Void = { _ in }

    /// The scroll document is laid out from its top edge.
    override public var isFlipped: Bool { true }

    /// Results accept arrow, Return and Escape from the key loop.
    override public var acceptsFirstResponder: Bool { true }

    /// While the results hold the keyboard, the system focus ring goes round their shown part, so the place of focus is
    /// visible before an arrow chooses a result; the host calls `noteFocusRingMaskChanged()` as the results scroll.
    override open var focusRingMaskBounds: NSRect {
        visibleRect.insetBy(dx: 3, dy: 3)
    }

    /// The ring's shape: the shown part of the results, its corners rounded as the window's cards are.
    override open func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
    }

    /// Only a click in the already active window is an action.
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    /// Retains the native key bindings and the responder chain.
    override public func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    /// Chooses the next item.
    override public func moveDown(_ sender: Any?) { command(.next) }

    /// Chooses the previous item.
    override public func moveUp(_ sender: Any?) { command(.previous) }

    /// Opens the current item.
    override public func insertNewline(_ sender: Any?) { command(.commit) }

    /// Dismisses the surface that currently owns Escape.
    override public func cancelOperation(_ sender: Any?) { command(.cancel) }

    /// Dismisses overlays on a press in the document's background.
    override public func mouseDown(with event: NSEvent) { command(.background) }
}
