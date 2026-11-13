package import AppKit

/// A text field that takes a value set through Accessibility as an edit (a password manager, Voice Control, VoiceOver's
/// value editing, the acceptance runner by process id). AppKit's field reports such a value only while the field is
/// being edited, so a value set while another field has the focus, or in a window no display shows, never reached the
/// field's delegate; this one reports it as a typed change (`takeAccessibilityText`).
///
/// ```swift
/// let field = AccessibleTextField(string: "")
/// field.delegate = form   // hears controlTextDidChange for typed and Accessibility-set text alike
/// ```
package class AccessibleTextField: NSTextField {
    /// Takes a text as an edit; anything else as AppKit does.
    override package func setAccessibilityValue(_ accessibilityValue: Any?) {
        if !takeAccessibilityText(accessibilityValue) {
            super.setAccessibilityValue(accessibilityValue)
        }
    }
}

/// A password field that takes a value set through Accessibility as an edit. AppKit's secure field stores such a value
/// in its cell behind the field editor and never tells its delegate, so a form never saw it (a password manager's fill
/// left Continue disabled); this one reports it as a typed change (`takeAccessibilityText`).
package class AccessibleSecureField: NSSecureTextField {
    /// Takes a text as an edit; anything else as AppKit does.
    override package func setAccessibilityValue(_ accessibilityValue: Any?) {
        if !takeAccessibilityText(accessibilityValue) {
            super.setAccessibilityValue(accessibilityValue)
        }
    }
}

/// How a field takes a text set through Accessibility (`AccessibleTextField`, `AccessibleSecureField`).
extension NSTextField {
    /// Takes `accessibilityValue`, when it is a text, as an edit: into the field editor while the field is being edited
    /// and reported as the field editor reports a typed change, otherwise as the field's value, reported to the delegate
    /// as a typed change is. Returns false, changing nothing, for any other value.
    package func takeAccessibilityText(_ accessibilityValue: Any?) -> Bool {
        guard let text = accessibilityValue as? String else {
            return false
        }
        if let editor = currentEditor() {
            editor.string = text
            textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        } else {
            stringValue = text
            delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: self))
        }
        return true
    }
}
