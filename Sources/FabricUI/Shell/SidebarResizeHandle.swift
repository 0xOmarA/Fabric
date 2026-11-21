package import AppKit
internal import FabricStrings

/// The existing sidebar divider's keyboard stop, with a focus ring inside its drag gutter.
package final class SidebarResizeHandle: NSView {
    /// Starts as a visible accessibility splitter whenever the list pane is drawn.
    package init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(L10n.shortcutSidebarDivider())
        focusRingType = .exterior
    }

    /// Views are built in code.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The sidebar's divider takes focus while visible.
    override package var acceptsFirstResponder: Bool {
        !isHiddenOrHasHiddenAncestor
    }

    /// The split view still receives all mouse presses and drags.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The focus ring is inset so it stays in the sidebar gutter.
    override package var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    /// The divider's focus ring.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 2, yRadius: 2).fill()
    }

    /// Updates the focus ring when the keyboard arrives.
    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        noteFocusRingMaskChanged()
        return accepted
    }

    /// Removes the focus ring when the keyboard leaves.
    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        noteFocusRingMaskChanged()
        return accepted
    }
}
