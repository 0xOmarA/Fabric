public import AppKit

/// A static text of the page (title, body, lines, notices): a wrapping label that never takes focus.
open class SetupFormLabel: NSTextField {
    /// A label of `text`, wrapping at word boundaries, at most `lines` lines (0: any number).
    package init(text: NSAttributedString, lines: Int = 0) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = lines
        cell?.wraps = true
        cell?.truncatesLastVisibleLine = true
        attributedStringValue = text
    }

    /// A label of plain text in one font and ink, using the same native measurement as an attributed label.
    package convenience init(text: String, font: NSFont, ink: NSColor, lines: Int = 0) {
        self.init(text: NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink]), lines: lines)
    }

    /// Labels are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Never in the key view loop.
    override public var acceptsFirstResponder: Bool {
        false
    }

    /// How far the text starts in from the label's leading edge: the cell's inset and the text container's 2 pt line
    /// fragment padding.
    package var inkInset: CGFloat {
        (cell?.drawingRect(forBounds: SetupTextMetrics.probeRect).minX ?? 0) + SetupTextMetrics.lineFragmentPadding
    }

    /// The width the label takes on one line.
    package var unwrappedWidth: CGFloat {
        cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width.rounded(.up) ?? 0
    }

    /// The label's height at `width`.
    package func height(forColumnWidth width: CGFloat) -> CGFloat {
        cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height.rounded(.up) ?? 0
    }
}
