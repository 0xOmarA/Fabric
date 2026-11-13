package import AppKit
internal import FabricStrings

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
    /// The most the field takes, and who hears of a larger entry: nil takes anything (a password). With a limit, a
    /// change that would make the text longer (a typed key, a paste, a drop, a value set through Accessibility) is
    /// refused before it reaches the field editor, so megabytes pasted into a recovery key field are never laid out or
    /// scanned on the main thread; `EntryLimit.refused` gets the refused text to tell what it was.
    package var entryLimit: EntryLimit?

    /// Takes a text as an edit, within `entryLimit`; anything else as AppKit does.
    override package func setAccessibilityValue(_ accessibilityValue: Any?) {
        if let limit = entryLimit, let text = accessibilityValue as? String, text.utf16.count > limit.characters {
            limit.refused(RefusedEntry(text))
            return
        }
        if !takeAccessibilityText(accessibilityValue) {
            super.setAccessibilityValue(accessibilityValue)
        }
    }

    /// The field editor asks before every change (the text field is its delegate): a change that would pass
    /// `entryLimit` is refused and reported; any other goes ahead.
    @objc(textView:shouldChangeTextInRange:replacementString:)
    package func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let limit = entryLimit, let replacement = replacementString else {
            return true
        }
        let resulting = (textView.string as NSString).length - affectedCharRange.length + (replacement as NSString).length
        guard resulting > limit.characters else {
            return true
        }
        limit.refused(RefusedEntry(replacement))
        return false
    }
}

/// The most a field takes (`AccessibleSecureField.entryLimit`), in UTF-16 units as the field editor counts, and what
/// happens to a larger entry.
package struct EntryLimit {
    /// The most characters the field holds.
    package let characters: Int
    /// Hears each refused entry.
    package let refused: @MainActor (RefusedEntry) -> Void

    /// A limit of `characters`, reporting refusals to `refused`.
    package init(characters: Int, refused: @escaping @MainActor (RefusedEntry) -> Void) {
        self.characters = characters
        self.refused = refused
    }

    /// The recovery key fields' limit: a recovery key is 48 characters in groups of four (59 with its spaces) and a
    /// passphrase is a sentence; a few hundred characters hold either with room to spare.
    package static let recoveryCharacters = 512
}

/// An entry a limited field refused, told apart by what a person needs to hear about it.
package enum RefusedEntry: Sendable, Equatable {
    /// An exported keys file (`-----BEGIN MEGOLM SESSION DATA-----`, spec "Key exports"), kept whole for its import.
    case exportedKeys(ExportedKeysText)
    /// Anything else too long, with its length in characters.
    case tooLong(characters: Int)

    /// What `text` is. Only its first line is looked at to tell an exported keys file, so the check costs nothing
    /// however long the text is.
    package init(_ text: String) {
        if let keys = ExportedKeysText(text) {
            self = .exportedKeys(keys)
        } else {
            self = .tooLong(characters: (text as NSString).length)
        }
    }
}

/// The text of an exported keys file (`-----BEGIN MEGOLM SESSION DATA-----` … `-----END MEGOLM SESSION DATA-----`),
/// held whole for its import and never shown or logged.
package struct ExportedKeysText: Sendable, Equatable, CustomReflectable {
    /// The file's text.
    package let text: String

    /// The exported keys file `text` is, or nil when it does not begin as one (leading whitespace aside).
    package init?(_ text: String) {
        let head = text.utf8.prefix(256).drop { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        guard head.starts(with: Self.header.utf8) else {
            return nil
        }
        self.text = text
    }

    /// The header line the spec gives an export.
    package static let header = "-----BEGIN MEGOLM SESSION DATA-----"

    /// Reflection shows nothing of the file.
    package var customMirror: Mirror { Mirror(self, children: []) }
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

/// What a recovery key field says about an entry it refused (first run's Enter Your Recovery Key, Settings' Enter
/// Recovery Key…): an exported keys file is not a recovery key and goes to Import Keys; a long paste was not taken.
package enum RecoveryEntryWords {
    /// The sentence under the field for `refused`.
    package static func refusal(_ refused: RefusedEntry) -> String {
        switch refused {
        case .exportedKeys: L10n.recoveryEntryExportedKeys()
        case .tooLong(let characters): L10n.recoveryEntryTooLong(count: characters)
        }
    }
}
