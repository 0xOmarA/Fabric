package import AppKit

/// The 320 pt C36 detail content, either the line's explanation or the current status rows.
package final class HealthDetailBody: NSView {
    /// The size of the detail card’s explanation.
    package static let sentenceSize: CGFloat = 15

    /// The space above and below the status rows.
    private static let rowInset: CGFloat = 6

    /// The complete explanation of a line, inset on all sides.
    package init(sentence text: String, font: NSFont, ink: NSColor) {
        let sentence = NSTextField(wrappingLabelWithString: text)
        sentence.font = font
        sentence.textColor = ink
        sentence.isSelectable = false
        let width = HealthDetailSurface.width
        let inset = HealthDetailSurface.padding
        let measure = width - 2 * inset
        let height = sentence.sizeThatFits(CGSize(width: measure, height: .greatestFiniteMagnitude)).height.rounded(.up)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height + 2 * inset))
        sentence.frame = CGRect(x: inset, y: inset, width: measure, height: height)
        addSubview(sentence)
    }

    /// The status rows, each measured at the full card width.
    package init(rows: [StatusLineView]) {
        let width = HealthDetailSurface.width
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 0))
        installRows(rows)
    }

    /// Reconciles the displayed rows without taking surviving controls out of their window.
    package func installRows(_ rows: [StatusLineView]) {
        for view in subviews where !rows.contains(where: { $0 === view }) {
            view.removeFromSuperview()
        }
        let width = HealthDetailSurface.width
        var top = Self.rowInset
        for row in rows {
            let height = row.rowHeight(forWidth: width)
            row.frame = CGRect(x: 0, y: top, width: width, height: height)
            row.autoresizingMask = [.width]
            if !subviews.contains(where: { $0 === row }) {
                addSubview(row)
            }
            top += height
        }
        setAccessibilityChildren(rows)
        frame.size.height = top + Self.rowInset
    }

    /// The host supplies the current details.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-down reading coordinates.
    override package var isFlipped: Bool { true }
}
