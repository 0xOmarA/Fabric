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

/// The cell of `SetupTextInput` and `SetupLineLabel`: the kit's `SetupLineTextCell`, its plain placeholder in the setup
/// field font and the placeholder role.
final class SetupInputCell: SetupLineTextCell {
    /// The setup field font in `metaText`.
    override var placeholderFallback: (font: NSFont, ink: NSColor) {
        (SetupText.fieldFont, FabricColor.color(.metaText))
    }
}

/// The cell of `SetupSecureInput`: the kit's `SetupLineSecureCell`, which logs a client's typing as every secure field of
/// the app does (`AccessibleSecureFieldCell`).
final class SetupSecureInputCell: SetupLineSecureCell {
    /// The setup field font in `metaText`.
    override var placeholderFallback: (font: NSFont, ink: NSColor) {
        (SetupText.fieldFont, FabricColor.color(.metaText))
    }

    /// The route and disposition of a client's typing, never its text.
    override func record(_ event: SecureEntryEvent, by route: ClientTextRoute) {
        AccessibleSecureFieldCell.log(event, by: route)
    }
}
