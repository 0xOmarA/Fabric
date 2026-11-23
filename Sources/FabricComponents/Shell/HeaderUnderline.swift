package import AppKit

/// The selected tab's underline: a 2 pt bar with 1 pt corners in `tabUnderline` that takes no clicks, so a click on it
/// reaches what lies under it.
package final class HeaderUnderline: NSView {
    /// An underline.
    package init(radius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        setAccessibilityElement(false)
    }

    /// Underlines are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Updates this indicator with the header's current ink.
    package func show(_ colour: NSColor) {
        layer?.backgroundColor = colour.cgColor
    }

    /// Clicks pass through.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
