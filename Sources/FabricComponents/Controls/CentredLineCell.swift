public import AppKit

/// The cell of a one-line label in a box of its own height (a badge, a chip): its line placed so the capitals' middle
/// is the box's middle, rather than AppKit's, which draws the line from the top of the box (`CenteredTextTests`: a
/// search result's 16 pt badge drew its capitals 1.9 pt above the middle).
open class CentredLineCell: NSTextFieldCell {
    /// The text system's line measures.
    private static let layout = NSLayoutManager()

    /// The line's rectangle: AppKit's across, and down so the capitals' middle lies on the middle of `rect`.
    override open func drawingRect(forBounds rect: NSRect) -> NSRect {
        let base = super.drawingRect(forBounds: rect)
        guard let font else {
            return base
        }
        let baseline = Self.layout.defaultBaselineOffset(for: font)
        let line = Self.layout.defaultLineHeight(for: font)
        // A text field draws from the top (`NSTextField.isFlipped`).
        let top = rect.midY - (baseline - font.capHeight / 2)
        return NSRect(x: base.minX, y: (top * 2).rounded() / 2, width: base.width, height: line)
    }
}
