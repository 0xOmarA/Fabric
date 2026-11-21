package import AppKit
package import FabricComponents

/// The setup window's text fields (DESIGN 3.22.2), whose resting text sits on the line the field editor draws it on.
///
/// AppKit's single-line text field cell lays Lato's line out about 5 pt higher than the field editor does in the same
/// frame (measured at 2x: the capitals' top 0.5 pt above the frame at rest, 4.9 pt below it while editing; the system
/// font sits on one line in both), so a field centred for its resting text dropped its text and insertion point 5 pt
/// the moment it was clicked. These fields' cells draw the text and the placeholder with the text system's own line
/// layout (`SetupEditorLine`), the layout the field editor uses, so the line a person sees is the same at rest, while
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
package final class SetupLineLabel: SetupFormLabel, SetupEditorSuffix {
    /// A label of `text`, never editable or selectable.
    init(_ text: NSAttributedString) {
        super.init(text: text, lines: 1)
        usesSingleLineMode = true
        cell?.wraps = false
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

    /// How far the text starts in from the label's leading edge: the cell's inset and the line fragment padding.
    package var textInset: CGFloat { inkInset }

    /// The width the label takes on one line.
    package var fittingWidth: CGFloat { unwrappedWidth }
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
        SetupEditorLine.draw(SetupFieldLine.shown(self, text: attributedStringValue), in: drawingRect(forBounds: cellFrame), cell: self)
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
        SetupEditorLine.draw(SetupFieldLine.shown(self, text: attributedStringValue), in: drawingRect(forBounds: cellFrame), cell: self)
    }
}

/// How a setup field's line is drawn at rest: with the text system's line layout from the top of the cell's drawing
/// rectangle, after the field editor's 2 pt line fragment padding, clipped to the rectangle.
enum SetupFieldLine {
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
        let drop = SetupEditorLine.centre(of: content, secure: cell is NSSecureTextFieldCell)
            - SetupEditorLine.centre(of: font, secure: false)
        return (placeholder, drop)
    }

}
