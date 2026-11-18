package import AppKit
internal import FabricCore
internal import FabricStrings

/// A text field that takes a value set through Accessibility as an edit (a password manager, Voice Control, VoiceOver's
/// value editing, the acceptance runner by process id). AppKit's field reports such a value only while the field is
/// being edited, so a value set while another field has the focus, or in a window no display shows, never reached the
/// field's delegate; this one reports it as a typed change (`takeAccessibilityText`). An assistive application out of
/// process reaches the field's cell, not the field (`AccessibleTextFieldCell`), which hands its typing to the field.
///
/// ```swift
/// let field = AccessibleTextField(string: "")
/// field.delegate = form   // hears controlTextDidChange for typed and Accessibility-set text alike
/// ```
package class AccessibleTextField: NSTextField {
    /// The cell an assistive application reaches.
    override package class var cellClass: AnyClass? {
        get { AccessibleTextFieldCell.self }
        set {}
    }

    /// Whether the field takes the keyboard focus once it is in a window: a sheet's one field, which the person types in
    /// at once (Rename Device, 3.24.3).
    package var takesFocusWhenShown = false

    /// A field whose cell knows it.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        (cell as? AccessibleTextFieldCell)?.field = self
    }

    /// Takes the focus when it asks to and has just come into a window.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if takesFocusWhenShown, let window = FormKit.window(of: self) {
            window.makeFirstResponder(self)
        }
    }

    /// A field from an archive, whose cell knows it.
    package required init?(coder: NSCoder) {
        super.init(coder: coder)
        (cell as? AccessibleTextFieldCell)?.field = self
    }

    /// Takes a text as an edit; anything else as AppKit does.
    override package func setAccessibilityValue(_ accessibilityValue: Any?) {
        if !takeAccessibilityText(accessibilityValue) {
            super.setAccessibilityValue(accessibilityValue)
        }
    }

    /// Text a client inserts at the selection through the field rather than its cell: as the cell takes it.
    override package func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        if !ClientTyping.take(accessibilitySelectedText, as: NSAccessibility.Attribute.selectedText.rawValue, into: self) {
            super.setAccessibilitySelectedText(accessibilitySelectedText)
        }
    }

    /// Whether a confirm has something to do: the field's action, which every owner here makes what Return does
    /// (`PrefsTextField`, `FormTextBox`); a subclass with a confirm of its own says so too.
    package var confirms: Bool {
        action != nil
    }

    /// An Accessibility confirm (VoiceOver, Voice Control, the in-app driver, a client out of process through the field
    /// or its cell) does what Return does: the field's action. AppKit's own confirm of a field being edited does
    /// neither, so a person whose tool confirms the field instead of typing Return saved nothing (rows B19, B20, K12).
    override package func accessibilityPerformConfirm() -> Bool {
        if let action, sendAction(action, to: target) {
            return true
        }
        return super.accessibilityPerformConfirm()
    }

    /// A request from an assistive application out of process as AppKit hands it to the field: Confirm does what Return
    /// does (`accessibilityPerformConfirm`); every other request goes on as AppKit's. Deprecated with AppKit's method,
    /// which it overrides.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated override package func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let confirmed = action == .confirm && MainActor.assumeIsolated { confirms && accessibilityPerformConfirm() }
        if !confirmed {
            super.accessibilityPerformAction(action)
        }
    }

    /// Confirm is offered while the field has a Return of its own.
    override package func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        selector == #selector(accessibilityPerformConfirm) ? confirms || super.isAccessibilitySelectorAllowed(selector) : super.isAccessibilitySelectorAllowed(selector)
    }
}

/// A password field that takes a value set through Accessibility as an edit. AppKit's secure field stores such a value
/// in its cell behind the field editor and never tells its delegate, so a form never saw it (a password manager's fill
/// left Continue disabled); this one reports it as a typed change (`takeAccessibilityText`). An assistive application
/// out of process reaches the field's cell, not the field (`AccessibleSecureFieldCell`), which hands the field both ways
/// such a client types: a value set, and text inserted at the field editor's selection.
package class AccessibleSecureField: NSSecureTextField {
    /// The cell an assistive application reaches.
    override package class var cellClass: AnyClass? {
        get { AccessibleSecureFieldCell.self }
        set {}
    }

    /// A field whose cell knows it.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        (cell as? AccessibleSecureFieldCell)?.field = self
    }

    /// A field from an archive, whose cell knows it.
    package required init?(coder: NSCoder) {
        super.init(coder: coder)
        (cell as? AccessibleSecureFieldCell)?.field = self
    }

    /// The most the field takes, and who hears of a larger entry: nil takes anything (a password). With a limit, a
    /// change that would make the text longer (a typed key, a paste, a drop, a value set through Accessibility) is
    /// refused before it reaches the field editor, so megabytes pasted into a recovery key field are never laid out or
    /// scanned on the main thread; `EntryLimit.refused` gets the refused text to tell what it was.
    package var entryLimit: EntryLimit?

    /// How many changes the field editor reported to the field while it edited (`textDidChange(_:)`), so a client's
    /// insertion it did not report is told to the form all the same (`AccessibleSecureFieldCell.takeClientText`).
    private(set) var reportedChanges = 0

    /// The field editor reported a change: counted, then handed on as AppKit does (to the delegate as
    /// `controlTextDidChange`).
    override package func textDidChange(_ notification: Notification) {
        reportedChanges += 1
        super.textDidChange(notification)
    }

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

    /// Text a client inserts at the selection through the field rather than its cell: as the cell takes it.
    override package func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        let cell = cell as? AccessibleSecureFieldCell
        if cell?.takeClientText(accessibilitySelectedText, as: NSAccessibility.Attribute.selectedText.rawValue, by: .fieldSelectedText) != true {
            super.setAccessibilitySelectedText(accessibilitySelectedText)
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

/// The cell of `AccessibleSecureField`: the element an assistive application out of process gets for the field (its
/// AXTextField with the subrole AXSecureTextField; the field itself is not one). AppKit's secure cell takes a value a
/// client sets into its own string without the field's editing path, so the form never heard of it, and refuses text a
/// client inserts at the selection (VoiceOver's typing, dictation, a password manager: focus, then AXSelectedText),
/// so a password typed that way landed nowhere and Continue stayed disabled. This cell hands both to its field: a value
/// as the field's own Accessibility value (`AccessibleSecureField.setAccessibilityValue(_:)`, within its entry limit),
/// an insertion into the field editor at its selection as typed text (refused there past the entry limit), or, while
/// the field is not being edited, after the text it holds. Reading stays as AppKit's: the field's text is never read
/// out.
///
/// A client's set can arrive by three routes: the cell's legacy `accessibilitySetValue(_:forAttribute:)` (measured for
/// an AppKit form, 2026-11-15; AppKit sends the cell's own `setAccessibilityValue(_:)` there too), the cell's own
/// `setAccessibilitySelectedText(_:)`, and the field's (`AccessibleSecureField`); a field hosted in SwiftUI (the Create an Account sheet) still left its form
/// empty on 2026-11-16, so every route is taken and each set logs its route (`ClientTextRoute`), never its text.
package class AccessibleSecureFieldCell: NSSecureTextFieldCell {
    /// The two attributes a client types with.
    private static let typed: Set<String> = [NSAccessibility.Attribute.value.rawValue, NSAccessibility.Attribute.selectedText.rawValue]

    /// The field the cell draws, which a client's typing goes to; set by the field.
    weak var field: AccessibleSecureField?

    /// A client may set the value and insert text while the field is editable.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        let typing = MainActor.assumeIsolated { Self.typed.contains(attribute.rawValue) ? field.map { $0.isEditable && $0.isEnabled } : nil }
        return typing ?? super.accessibilityIsAttributeSettable(attribute)
    }

    /// A client's set: a value or an insertion reaches the field as an edit (`takeClientText`); anything else as AppKit
    /// does.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        let text = value as? String
        let name = attribute.rawValue
        if !MainActor.assumeIsolated({ takeClientText(text, as: name, by: .cellLegacy) }) {
            super.accessibilitySetValue(value, forAttribute: attribute)
        }
    }

    /// A client's insertion through the cell's own setter: as the legacy set.
    override package func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        if !takeClientText(accessibilitySelectedText, as: NSAccessibility.Attribute.selectedText.rawValue, by: .cellSelectedText) {
            super.setAccessibilitySelectedText(accessibilitySelectedText)
        }
    }

    /// Hands `text`, which a client set as the attribute `name` by `route`, to the field; answers false, changing nothing,
    /// for any other attribute or value, or while the field is not editable.
    func takeClientText(_ text: String?, as name: String, by route: ClientTextRoute) -> Bool {
        guard Self.typed.contains(name), let text else {
            return false
        }
        guard let field = field else {
            Log.ui.notice("secure field: a client's text came by \(cases: route) to a cell without its field")
            return false
        }
        guard field.isEditable, field.isEnabled else {
            Log.ui.notice("secure field: a client's text came by \(cases: route) while the field takes none")
            return false
        }
        Log.ui.notice("secure field: a client's text came by \(cases: route), editing \(field.currentEditor() != nil, privacy: .public)")
        if name == NSAccessibility.Attribute.value.rawValue {
            field.setAccessibilityValue(text)
        } else if let editor = field.currentEditor() as? NSTextView {
            let reported = field.reportedChanges
            let before = editor.string
            editor.insertText(text, replacementRange: editor.selectedRange())
            if field.reportedChanges == reported, editor.string != before {
                // The editor took the text (it changed; a refused insertion changes nothing) without reporting it (A7 in the real app, 2026-11-16: both fields held the
                // password and the form never heard it): the form is told as typing tells it.
                Log.ui.notice("secure field: the editor reported no change for a client's insertion; the form is told")
                field.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
            }
        } else {
            field.setAccessibilityValue(field.stringValue + text)
        }
        return true
    }
}

/// The cell of `AccessibleTextField` (and of the fields built on it: the set-up pages', the forms', the Settings
/// fields', the reaction picker's search): the element an assistive application out of process gets for the field.
/// AppKit's cell takes a value a client sets into its own string without the field's editing path, so the form never
/// heard of it (measured: a value set while the field was not being edited left the form's text empty). This cell hands
/// a value and an insertion at the selection to its field as an edit (`ClientTyping.take`), by each route a client's set
/// arrives (`AccessibleSecureFieldCell`).
package class AccessibleTextFieldCell: NSTextFieldCell {
    /// The field the cell draws, which a client's typing goes to; set by the field.
    weak var field: NSTextField?

    /// A client may set the value and insert text while the field is editable.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        let name = attribute.rawValue
        return MainActor.assumeIsolated { ClientTyping.settable(name, in: field) } ?? super.accessibilityIsAttributeSettable(attribute)
    }

    /// A client's set: a value or an insertion reaches the field as an edit; anything else as AppKit does.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        let text = value as? String
        let name = attribute.rawValue
        if !MainActor.assumeIsolated({ ClientTyping.take(text, as: name, into: field) }) {
            super.accessibilitySetValue(value, forAttribute: attribute)
        }
    }

    /// A client's value through the cell's own setter: as the legacy set.
    override package func setAccessibilityValue(_ accessibilityValue: Any?) {
        if !ClientTyping.take(accessibilityValue as? String, as: NSAccessibility.Attribute.value.rawValue, into: field) {
            super.setAccessibilityValue(accessibilityValue)
        }
    }

    /// A client's insertion through the cell's own setter: as the legacy set.
    override package func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        if !ClientTyping.take(accessibilitySelectedText, as: NSAccessibility.Attribute.selectedText.rawValue, into: field) {
            super.setAccessibilitySelectedText(accessibilitySelectedText)
        }
    }

    /// A client's Confirm, which an assistive application out of process sends the cell: what Return does in the field,
    /// where it has one (`AccessibleTextField.accessibilityPerformConfirm`); anything else as AppKit does.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let confirmed = action == .confirm && MainActor.assumeIsolated { () -> Bool in
            guard let field = field as? AccessibleTextField, field.confirms else {
                return false
            }
            return field.accessibilityPerformConfirm()
        }
        if !confirmed {
            super.accessibilityPerformAction(action)
        }
    }

    /// The cell's actions, Confirm among them while the field has a Return of its own.
    @available(macOS, deprecated: 10.10, message: "AppKit asks an AppKit cell for a client through this method")
    nonisolated override package func accessibilityActionNames() -> [NSAccessibility.Action] {
        let names = super.accessibilityActionNames()
        let offers = MainActor.assumeIsolated { (field as? AccessibleTextField)?.confirms == true }
        return offers && !names.contains(.confirm) ? names + [.confirm] : names
    }
}

/// The cell of the app's search fields (the toolbar's search, the members page's Find members): as
/// `AccessibleTextFieldCell`, for a search field's cell.
package class AccessibleSearchFieldCell: NSSearchFieldCell {
    /// The field the cell draws, which a client's typing goes to; set by the field.
    weak var field: NSSearchField?

    /// A client may set the value and insert text while the field is editable.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        let name = attribute.rawValue
        return MainActor.assumeIsolated { ClientTyping.settable(name, in: field) } ?? super.accessibilityIsAttributeSettable(attribute)
    }

    /// A client's set: a value or an insertion reaches the field as an edit; anything else as AppKit does.
    @available(macOS, deprecated: 10.10, message: "AppKit sends a client's request to an AppKit cell through this method")
    nonisolated override package func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        let text = value as? String
        let name = attribute.rawValue
        if !MainActor.assumeIsolated({ ClientTyping.take(text, as: name, into: field) }) {
            super.accessibilitySetValue(value, forAttribute: attribute)
        }
    }

    /// A client's value through the cell's own setter: as the legacy set.
    override package func setAccessibilityValue(_ accessibilityValue: Any?) {
        if !ClientTyping.take(accessibilityValue as? String, as: NSAccessibility.Attribute.value.rawValue, into: field) {
            super.setAccessibilityValue(accessibilityValue)
        }
    }

    /// A client's insertion through the cell's own setter: as the legacy set.
    override package func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        if !ClientTyping.take(accessibilitySelectedText, as: NSAccessibility.Attribute.selectedText.rawValue, into: field) {
            super.setAccessibilitySelectedText(accessibilitySelectedText)
        }
    }
}

/// How the plain and search field cells take what an assistive application out of process types into them: the two
/// attributes such a client types with, a value (a password manager's fill, Voice Control, VoiceOver's value editing)
/// and text inserted at the selection (VoiceOver's typing, dictation), each handed to the field as an edit its form
/// hears. (The secure field's cell takes them in `AccessibleSecureFieldCell.takeClientText`, with its entry limit.)
@MainActor
enum ClientTyping {
    /// The two attributes a client types with.
    static let attributes: Set<String> = [NSAccessibility.Attribute.value.rawValue, NSAccessibility.Attribute.selectedText.rawValue]

    /// Whether a client may set the attribute `name` of `field`'s cell: while the field is editable for the two typing
    /// attributes; nil (AppKit's answer) for any other attribute or without a field.
    static func settable(_ name: String, in field: NSTextField?) -> Bool? {
        guard attributes.contains(name), let field else {
            return nil
        }
        return field.isEditable && field.isEnabled
    }

    /// Hands `text`, which a client set as the attribute `name` on `field`'s cell, to the field: a value as the field's
    /// edit (`takeAccessibilityText`), an insertion into the field editor at its selection as typed text, or, while the
    /// field is not being edited, after the text it holds. Answers false, changing nothing, for any other attribute or
    /// value, or while the field is not editable.
    static func take(_ text: String?, as name: String, into field: NSTextField?) -> Bool {
        guard attributes.contains(name), let text, let field, field.isEditable, field.isEnabled else {
            return false
        }
        if name == NSAccessibility.Attribute.value.rawValue {
            _ = field.takeAccessibilityText(text)
        } else if let editor = field.currentEditor() as? NSTextView {
            editor.insertText(text, replacementRange: editor.selectedRange())
        } else {
            _ = field.takeAccessibilityText(field.stringValue + text)
        }
        return true
    }
}

/// How a client's text reached a secure field, for the log.
package enum ClientTextRoute: Sendable, Equatable {
    /// The cell's legacy `accessibilitySetValue(_:forAttribute:)`.
    case cellLegacy
    /// The cell's `setAccessibilitySelectedText(_:)`.
    case cellSelectedText
    /// The field's `setAccessibilitySelectedText(_:)`.
    case fieldSelectedText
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
