package import AppKit

/// A text field cell that draws its resting text, and its prompt while the field or its field editor holds nothing, on
/// the line the field editor types on (`SetupEditorLine`). AppKit's own cell, and the field editor when it draws a
/// placeholder, lay a large face out a few points above that line, so the prompt would hang above the caret, the typed
/// text and any label beside the field (the New Message To field, A114).
///
/// ```swift
/// override class var cellClass: AnyClass? { get { EditorLineFieldCell.self } set {} }
/// (field.cell as? EditorLineFieldCell)?.prompt = NSAttributedString(string: "Name or address", attributes: attributes)
/// ```
package final class EditorLineFieldCell: AccessibleTextFieldCell {
    /// A cell with no prompt shows nothing while empty.
    package static let noPrompt = NSAttributedString()

    /// The prompt shown while the field holds nothing, also while it has the keyboard.
    package var prompt = EditorLineFieldCell.noPrompt

    /// Assistive clients that reach the cell read the prompt the field shows.
    package override func accessibilityPlaceholderValue() -> String? {
        prompt.length > 0 ? prompt.string : nil
    }

    /// The field editor draws typed text while the field is edited; the prompt is drawn here in every state.
    package override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let line = drawingRect(forBounds: cellFrame)
        if let editor = (controlView as? NSControl)?.currentEditor() {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            if editor.string.isEmpty {
                SetupEditorLine.draw((prompt, 0), in: line, cell: self)
            }
            return
        }
        SetupEditorLine.draw((stringValue.isEmpty ? prompt : attributedStringValue, 0), in: line, cell: self)
    }
}
