package import AppKit
internal import FabricComponents

/// The setup window's text fields (DESIGN 3.22.2), whose resting text sits on the line the field editor draws it on.
///
/// AppKit's single-line text field cell lays Lato's line out about 5 pt higher than the field editor does in the same
/// frame (measured at 2x: the capitals' top 0.5 pt above the frame at rest, 4.9 pt below it while editing; the system
/// font sits on one line in both), so a field centred for its resting text dropped its text and insertion point 5 pt
/// the moment it was clicked. These fields' cells draw the text and the placeholder with the text system's own line
/// layout (`SetupFieldLine`), the layout the field editor uses, so the line a person sees is the same at rest, while
/// editing and where the insertion point stands, and the box centres that one line. A secure field's bullets are AppKit's
/// at rest and while editing alike (`SetupSecureInputCell`).
package class SetupTextInput: AccessibleTextField {
    /// The cell that draws the resting line as the field editor does.
    override package class var cellClass: AnyClass? {
        get { SetupInputCell.self }
        set {}
    }
}

/// `SetupTextInput` for a password, recovery key or other secret.
package final class SetupSecureInput: AccessibleSecureField {
    /// The cell that draws the placeholder on the field editor's line.
    override package class var cellClass: AnyClass? {
        get { SetupSecureInputCell.self }
        set {}
    }
}

/// A one-line label drawn on a setup field's line: the suffix after what a field holds (":example.org").
package final class SetupLineLabel: NSTextField {
    /// A label of `text`, never editable or selectable.
    init(_ text: NSAttributedString) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = true
        cell?.wraps = false
        attributedStringValue = text
    }

    /// Labels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cell that draws the line as a setup field does.
    override package class var cellClass: AnyClass? {
        get { SetupInputCell.self }
        set {}
    }

    /// Never in the key view loop.
    override package var acceptsFirstResponder: Bool {
        false
    }

    /// How far the text starts in from the label's leading edge: the cell's inset and the line fragment padding.
    package var textInset: CGFloat {
        (cell?.drawingRect(forBounds: SetupTextMetrics.probeRect).minX ?? 0) + SetupFieldLine.padding
    }

    /// The width the label takes on one line.
    var fittingWidth: CGFloat {
        cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)).width.rounded(.up) ?? 0
    }
}

/// The cell of `SetupTextInput` and `SetupLineLabel`, which takes an assistive application's typing as
/// `AccessibleTextFieldCell` does.
final class SetupInputCell: AccessibleTextFieldCell {
    /// Draws the text, or the placeholder while there is none, on the field editor's line; while the field is being
    /// edited the field editor draws instead, as AppKit's cell leaves it to.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard (controlView as? NSControl)?.currentEditor() == nil else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        SetupFieldLine.draw(SetupFieldLine.shown(self, text: attributedStringValue), in: drawingRect(forBounds: cellFrame), cell: self)
    }
}

/// The cell of `SetupSecureInput`: its placeholder on the field editor's line as `SetupInputCell` draws it; its bullets
/// as AppKit draws them, since the secure field editor (`NSSecureTextView`, AppKit's own) draws its bullets on a line of
/// its own, about 5 pt above where Lato's text sits (measured at 2x), and AppKit's secure cell draws them on that same
/// line, so the bullets stay where they are when the field is clicked.
final class SetupSecureInputCell: AccessibleSecureFieldCell {
    /// Draws the placeholder on the field editor's line while the field holds nothing; the bullets as AppKit does.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard stringValue.isEmpty, (controlView as? NSControl)?.currentEditor() == nil else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        SetupFieldLine.draw(SetupFieldLine.shown(self, text: attributedStringValue), in: drawingRect(forBounds: cellFrame), cell: self)
    }
}

/// How a setup field's line is drawn at rest: with the text system's line layout from the top of the cell's drawing
/// rectangle, after the field editor's 2 pt line fragment padding, clipped to the rectangle.
enum SetupFieldLine {
    /// The field editor's line fragment padding.
    static let padding = SetupTextMetrics.lineFragmentPadding
    /// How much of its colour a disabled field's text keeps.
    static let disabledAlpha: CGFloat = 0.5
    /// The layout manager line heights are read from.
    private static let measure = NSLayoutManager()

    /// The height of the line the text system lays `font`'s text out on: the field editor's line, which its insertion
    /// point spans.
    static func height(of font: NSFont) -> CGFloat {
        measure.defaultLineHeight(for: font)
    }

    /// How far below the top of `font`'s line the point sits that a box centres. A field showing letters centres the
    /// point midway between the line's centre (the insertion point's) and the capitals' centre (the text's): for Lato the
    /// two are within half a point of each other; for a monospaced code font they are a point apart, and the box splits
    /// it. A secure field shows bullets, which the system font draws on its line's centre, so it centres the line.
    static func centre(of font: NSFont, secure: Bool) -> CGFloat {
        guard !secure else {
            return height(of: font) / 2
        }
        return (height(of: font) / 2 + font.ascender - font.capHeight / 2) / 2
    }

    /// `value` on the nearest half point, a whole pixel at 2x.
    static func halfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    /// What a cell shows: `text`, or its placeholder while it holds nothing, with how far its line sits below the top
    /// of the field's: a placeholder in a font other than the field's (the setup field font, `SetupText.fieldFont`, over
    /// a secure field's system font or a code's monospaced one) has its own line, centred as the field's is; one in the
    /// field's own font (Settings' one-line input) sits on the field's line.
    static func shown(_ cell: NSTextFieldCell, text: NSAttributedString) -> (text: NSAttributedString, drop: CGFloat) {
        guard cell.stringValue.isEmpty else {
            return (text, 0)
        }
        let content = cell.font ?? SetupText.fieldFont
        let placeholder = cell.placeholderAttributedString
            ?? NSAttributedString(string: cell.placeholderString ?? "", attributes: [.font: SetupText.fieldFont, .foregroundColor: FabricColor.color(.metaText)])
        let font = (placeholder.length > 0 ? placeholder.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont : nil)
            ?? SetupText.fieldFont
        let drop = centre(of: content, secure: cell is NSSecureTextFieldCell) - centre(of: font, secure: false)
        return (placeholder, drop)
    }

    /// Draws `text` in `rect` on one line in `cell`'s alignment, a line longer than the rectangle clipped as the cell
    /// clips it (or cut as the cell's line break mode says, a suffix's middle), dimmed while `cell` is disabled.
    static func draw(_ shown: (text: NSAttributedString, drop: CGFloat), in rect: NSRect, cell: NSCell) {
        let text = shown.text
        guard text.length > 0 else {
            return
        }
        let line = NSMutableAttributedString(attributedString: text)
        let style = NSMutableParagraphStyle()
        style.alignment = cell.alignment
        style.lineBreakMode = cell.lineBreakMode == .byWordWrapping || cell.lineBreakMode == .byCharWrapping ? .byClipping : cell.lineBreakMode
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        if !cell.isEnabled {
            NSGraphicsContext.current?.cgContext.setAlpha(disabledAlpha)
        }
        line.draw(with: rect.insetBy(dx: padding, dy: 0).offsetBy(dx: 0, dy: shown.drop), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
    }
}
