public import AppKit

/// How a setup field's line is drawn by its own cell: with the text system's line layout from the top of the cell's
/// drawing rectangle, after the field editor's 2 pt line fragment padding, clipped to the rectangle
/// (`SetupEditorLine.draw`), the layout the field editor uses, so the line a person sees is the same at rest, while
/// editing and where the insertion point stands, and `SetupFieldBoxView` centres that one line.
///
/// AppKit's single-line cell lays Lato's line out about 5 pt higher than the field editor does in the same frame
/// (measured at 2x), and it is AppKit's cell that draws the placeholder while the field has the keyboard and holds
/// nothing. So the cell draws the placeholder itself whenever the field shows one, with the keyboard in it or not (the
/// owner's reports 2 and 3 of 2026-11-22: the sign-in page opens with the keyboard in its empty field, and the
/// placeholder sat 5 pt above the middle of the box), and its resting text while the field is not being edited; the
/// field editor draws what is typed.
@MainActor
package enum SetupFieldLine {
    /// What a cell shows: `text`, or its placeholder while the field holds nothing, with how far its line sits below
    /// the top of the field's: a placeholder in a font other than the field's (the setup field font over a secure
    /// field's system font or a code's monospaced one) has its own line, centred as the field's is; one in the field's
    /// own font sits on the field's line. `fallback` styles a placeholder given as a plain string.
    package static func shown(
        _ cell: NSTextFieldCell, text: NSAttributedString, empty: Bool, held: NSAttributedString?, fallback: (font: NSFont, ink: NSColor)
    ) -> (text: NSAttributedString, drop: CGFloat) {
        guard empty else {
            return (text, 0)
        }
        let content = cell.font ?? fallback.font
        let placeholder = held ?? cell.placeholderAttributedString
            ?? NSAttributedString(string: cell.placeholderString ?? "", attributes: [.font: fallback.font, .foregroundColor: fallback.ink])
        let font = (placeholder.length > 0 ? placeholder.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont : nil)
            ?? fallback.font
        let drop = SetupEditorLine.centre(of: content, secure: cell is NSSecureTextFieldCell)
            - SetupEditorLine.centre(of: font, secure: false)
        return (placeholder, drop)
    }

    /// Draws what `cell` shows on the field editor's line and answers true, or answers false where AppKit draws: what
    /// is typed while the field is being edited (the field editor draws it). A secure field's resting bullets are drawn
    /// here too, on the editor's line. `held` is the
    /// placeholder the cell holds aside while the field editor is up (`SetupPlaceholderHold`).
    package static func drawInterior(
        of cell: NSTextFieldCell, frame: NSRect, in controlView: NSView, held: NSAttributedString?, fallback: (font: NSFont, ink: NSColor)
    ) -> Bool {
        let editor = (controlView as? NSControl)?.currentEditor()
        let empty = editor.map { $0.string.isEmpty } ?? cell.stringValue.isEmpty
        guard empty || editor == nil else {
            return false
        }
        // NSCell.attributedStringValue can promote a plain value by setting it back on
        // the cell. That invalidates constraints mid-draw, which AppKit rejects when a
        // search field clears in the same display cycle as its results change.
        let text: NSAttributedString
        if empty {
            text = NSAttributedString(string: "")
        } else if !(cell is NSSecureTextFieldCell), let styled = cell.objectValue as? NSAttributedString {
            text = styled
        } else {
            let line = cell is NSSecureTextFieldCell
                ? String(repeating: SetupEditorLine.bullet, count: (cell.stringValue as NSString).length)
                : cell.stringValue
            text = NSAttributedString(string: line, attributes: [
                .font: cell.font ?? fallback.font, .foregroundColor: cell.textColor ?? .controlTextColor,
            ])
        }
        let tight = (cell as? SetupLineTextCell)?.tightLine ?? false
        SetupEditorLine.draw(
            shown(cell, text: text, empty: empty, held: held, fallback: fallback), in: cell.drawingRect(forBounds: frame), cell: cell,
            tight: tight ? cell.font ?? fallback.font : nil)
        return true
    }
}

/// A setup cell's placeholder, held aside while the field editor is up: AppKit draws a placeholder of its own on its own
/// line, 2.5 pt above the field editor's, for a field that has the keyboard and holds nothing (measured at 2x in
/// `CenteredTextTests`), so while the field is edited the cell gives AppKit none and draws the held one itself; a
/// placeholder set meanwhile is held too, and the cell's own placeholder is back when editing ends. Assistive
/// applications read the held placeholder throughout.
@MainActor
struct SetupPlaceholderHold {
    /// The placeholder held while the field editor is up; nil otherwise.
    private(set) var held: NSAttributedString?
    /// Whether the field editor is up.
    private(set) var editing = false

    /// Editing begins: `placeholder`, which the cell has just taken from AppKit (`SetupPlaceholderHold.release(from:)`),
    /// is held.
    mutating func begin(holding placeholder: NSAttributedString?) {
        guard !editing else { return }
        held = placeholder
        editing = true
    }

    /// The placeholder `cell` gives AppKit now, taken from it so AppKit draws none; call before `begin(holding:)`.
    static func release(from cell: NSTextFieldCell) -> NSAttributedString? {
        let placeholder = cell.placeholderAttributedString
            ?? cell.placeholderString.map { NSAttributedString(string: $0, attributes: [.font: cell.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)]) }
        cell.placeholderAttributedString = nil
        cell.placeholderString = nil
        return placeholder
    }

    /// Editing ends: answers the held placeholder, which the cell gives back to AppKit, and holds nothing.
    mutating func end() -> NSAttributedString? {
        guard editing else { return nil }
        editing = false
        defer { held = nil }
        return held
    }

    /// A placeholder set while editing: held, never given to AppKit; answers whether it was held.
    mutating func take(_ placeholder: NSAttributedString?) -> Bool {
        guard editing else { return false }
        held = placeholder
        return true
    }
}

/// The cell of a setup page's text field (`SetupFieldBoxView`'s field) and of a label drawn on such a field's line: its
/// resting text and its placeholder on the field editor's line (`SetupFieldLine`), taking an assistive application's
/// typing as `AccessibleTextFieldCell` does.
open class SetupLineTextCell: AccessibleTextFieldCell {
    /// The font and ink of a placeholder given as a plain string; the host's field font and placeholder role.
    open var placeholderFallback: (font: NSFont, ink: NSColor) {
        (font ?? .systemFont(ofSize: NSFont.systemFontSize), .placeholderTextColor)
    }

    /// Whether the field keeps the tight line (`SetupEditorLine.tightHeight(of:)`) at rest and while edited: for a font
    /// whose caret stands more than half a point above its capitals on the native line (Lato 15).
    package var tightLine = false

    /// The field editor of a field with the tight line, kept with the cell.
    private var tightEditor: TightFieldEditor?

    /// With the tight line, a field editor that keeps it (`TightFieldEditor`); otherwise AppKit's.
    override open func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard tightLine, let font else {
            return super.fieldEditor(for: controlView)
        }
        let editor = tightEditor ?? TightFieldEditor.make(for: font)
        editor.tightStyle = SetupEditorLine.tightStyle(of: font)
        tightEditor = editor
        return editor
    }

    /// The placeholder held aside while the field editor is up.
    private var hold = SetupPlaceholderHold()

    /// The placeholder; one set while the field is edited is held until editing ends.
    override open var placeholderAttributedString: NSAttributedString? {
        get { super.placeholderAttributedString }
        set {
            if !hold.take(newValue) {
                super.placeholderAttributedString = newValue
            }
        }
    }

    /// The placeholder assistive applications read, held or not.
    override open func accessibilityPlaceholderValue() -> String? {
        hold.held?.string ?? super.accessibilityPlaceholderValue()
    }

    /// The field editor comes up for a click: the placeholder is held aside first.
    override open func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        holdPlaceholder()
        super.edit(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, event: event)
        if tightLine { SetupEditorLine.tighten(textObj, font: font) }
    }

    /// The field editor comes up with a selection (the keyboard moved in): the placeholder is held aside first.
    override open func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        holdPlaceholder()
        super.select(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        if tightLine { SetupEditorLine.tighten(textObj, font: font) }
    }

    /// Takes the placeholder from AppKit and holds it, once per editing.
    private func holdPlaceholder() {
        guard !hold.editing else { return }
        let placeholder = SetupPlaceholderHold.release(from: self)
        hold.begin(holding: placeholder)
    }

    /// The field editor goes: the held placeholder is the cell's again.
    override open func endEditing(_ textObj: NSText) {
        if tightLine { SetupEditorLine.tighten(textObj, font: nil) }
        super.endEditing(textObj)
        if hold.editing {
            let placeholder = hold.end()
            super.placeholderAttributedString = placeholder
        }
    }

    /// Draws the text or the placeholder on the field editor's line; while text is being typed the field editor draws
    /// it, as AppKit's cell leaves it to.
    override open func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        if !SetupFieldLine.drawInterior(of: self, frame: cellFrame, in: controlView, held: hold.held, fallback: placeholderFallback) {
            super.drawInterior(withFrame: cellFrame, in: controlView)
        }
    }
}

/// The cell of a setup page's secure field: its placeholder, with the keyboard in the field or not, and its resting
/// bullets on the field editor's line, as `SetupLineTextCell` draws its text, so the bullets stay where they are when
/// the field is clicked (AppKit's own secure cell drew them 1 pt below its editor's).
open class SetupLineSecureCell: SecureEntryCell {
    /// The font and ink of a placeholder given as a plain string; the host's field font and placeholder role.
    open var placeholderFallback: (font: NSFont, ink: NSColor) {
        (font ?? .systemFont(ofSize: NSFont.systemFontSize), .placeholderTextColor)
    }

    /// The placeholder held aside while the field editor is up.
    private var hold = SetupPlaceholderHold()

    /// The placeholder; one set while the field is edited is held until editing ends.
    override open var placeholderAttributedString: NSAttributedString? {
        get { super.placeholderAttributedString }
        set {
            if !hold.take(newValue) {
                super.placeholderAttributedString = newValue
            }
        }
    }

    /// The placeholder assistive applications read, held or not.
    override open func accessibilityPlaceholderValue() -> String? {
        hold.held?.string ?? super.accessibilityPlaceholderValue()
    }

    /// The field editor comes up for a click: the placeholder is held aside first.
    override open func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        holdPlaceholder()
        super.edit(withFrame: rect.offsetBy(dx: 0, dy: SetupEditorLine.secureEditorDrop), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    /// The field editor comes up with a selection (the keyboard moved in): the placeholder is held aside first.
    override open func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        holdPlaceholder()
        super.select(
            withFrame: rect.offsetBy(dx: 0, dy: SetupEditorLine.secureEditorDrop), in: controlView, editor: textObj, delegate: delegate, start: selStart,
            length: selLength)
    }

    /// Takes the placeholder from AppKit and holds it, once per editing.
    private func holdPlaceholder() {
        guard !hold.editing else { return }
        let placeholder = SetupPlaceholderHold.release(from: self)
        hold.begin(holding: placeholder)
    }

    /// The field editor goes: the held placeholder is the cell's again.
    override open func endEditing(_ textObj: NSText) {
        super.endEditing(textObj)
        if hold.editing {
            let placeholder = hold.end()
            super.placeholderAttributedString = placeholder
        }
    }

    /// Draws the placeholder on the field editor's line while the field holds nothing; the bullets as AppKit does.
    override open func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        if !SetupFieldLine.drawInterior(of: self, frame: cellFrame, in: controlView, held: hold.held, fallback: placeholderFallback) {
            super.drawInterior(withFrame: cellFrame, in: controlView)
        }
    }
}

/// The field editor of a field that keeps the tight line (`SetupEditorLine.tightHeight(of:)`): its typing attributes
/// always carry that line, so an empty field's insertion point stands on it too. AppKit's shared field editor rebuilds
/// its typing attributes whenever the field's colours or appearance change, and an empty field's insertion point then
/// stood on the native line, half a point below a typed field's (`CenteredTextTests`).
package final class TightFieldEditor: NSTextView {
    /// The line kept.
    package var tightStyle: NSParagraphStyle?

    /// The typing attributes, with the tight line.
    override package var typingAttributes: [NSAttributedString.Key: Any] {
        get {
            var attributes = super.typingAttributes
            if let tightStyle {
                attributes[.paragraphStyle] = tightStyle
            }
            return attributes
        }
        set {
            super.typingAttributes = newValue
        }
    }

    /// A field editor for `font`'s tight line.
    package static func make(for font: NSFont) -> TightFieldEditor {
        let editor = TightFieldEditor(frame: .zero)
        editor.isFieldEditor = true
        editor.tightStyle = SetupEditorLine.tightStyle(of: font)
        return editor
    }
}
