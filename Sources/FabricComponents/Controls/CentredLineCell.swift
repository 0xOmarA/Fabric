public import AppKit

/// The cell of a one-line label in a box of its own height (a badge, a chip): its line placed so the capitals' middle
/// is the box's middle, rather than AppKit's, which draws the line from the top of the box (`CenteredTextTests`: a
/// search result's 16 pt badge drew its capitals 1.9 pt above the middle).
open class CentredLineCell: NSTextFieldCell {
    /// The text system's line measures.
    private static let layout = NSLayoutManager()
    /// Whether a line wider than the box stays centred on it, so the box cuts both ends alike (Slack's workspace
    /// initials); off, AppKit's rectangle cuts the end.
    public var centresOverflow = false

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
        let width = centresOverflow ? max(base.width, attributedStringValue.size().width.rounded(.up)) : base.width
        let x = width > base.width ? rect.midX - width / 2 : base.minX
        return NSRect(x: x, y: (top * 2).rounded() / 2, width: width, height: line)
    }

    /// Draws the line itself from the top of `drawingRect(forBounds:)`, with the text system's line layout, so its
    /// baseline is the one the rectangle was computed for (AppKit's own drawing put a suggestion row's words 0.52 pt
    /// low in the same rectangle).
    override open func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard (controlView as? NSControl)?.currentEditor() == nil else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        SetupEditorLine.draw((attributedStringValue, 0), in: drawingRect(forBounds: cellFrame), cell: self)
    }
}

/// A one-line label whose capitals sit on the middle of its frame (`CentredLineCell`), configured as
/// `NSTextField(labelWithString:)` configures a label.
open class CentredLineLabel: NSTextField {
    /// The centring cell.
    override open class var cellClass: AnyClass? {
        get { CentredLineCell.self }
        set {}
    }

    /// A label showing `string`.
    public convenience init(centring string: String) {
        self.init(frame: .zero)
        stringValue = string
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = false
        isSelectable = false
        lineBreakMode = .byClipping
    }
}
