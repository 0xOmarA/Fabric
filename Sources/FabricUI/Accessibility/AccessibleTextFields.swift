package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings

/// The app's existing plain editor entry point uses the kit's accessibility behavior.
package class AccessibleTextField: AccessibleTextFieldView {
    /// Whether the field has a native confirm action.
    override package var confirms: Bool { super.confirms }

    /// Routes a confirm to the shared native editor.
    override package func accessibilityPerformConfirm() -> Bool { super.accessibilityPerformConfirm() }

    /// Routes the cell's legacy accessibility request to the shared editor.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated override package func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        super.accessibilityPerformAction(action)
    }

    /// Exposes confirm to the same clients as the kit field.
    override package func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        super.isAccessibilitySelectorAllowed(selector)
    }
}

/// The kit's native cell under its existing name.
package typealias AccessibleTextFieldCell = FabricComponents.AccessibleTextFieldCell

/// Adapts the shared native search cell to existing toolbar and Details fields.
package class AccessibleSearchFieldCell: AccessibleSearchCell {
    /// Attaches the field to the kit's weak reference.
    package var field: NSSearchField? {
        get { editedField }
        set { editedField = newValue }
    }
}

/// Configures diagnostics for the existing secure editor.
package class AccessibleSecureField: AccessibleSecureFieldView {
    /// Supplies the app's recovery outcome while the native field enforces the length limit.
    package var entryLimit: EntryLimit? {
        didSet {
            nativeEntryLimit = entryLimit.map { limit in
                NativeSecureEntryLimit(characters: limit.characters) { text in limit.refused(RefusedEntry(text)) }
            }
        }
    }

    /// The kit's native cell with Fabric's diagnostic sink.
    override package class var cellClass: AnyClass? {
        get { AccessibleSecureFieldCell.self }
        set {}
    }
}

/// Records the secure editor's route and disposition without the client's entered text.
package class AccessibleSecureFieldCell: SecureEntryCell {
    /// Keeps diagnostics in the application's structured log.
    override package func record(_ event: SecureEntryEvent, by route: ClientTextRoute) {
        Self.log(event, by: route)
    }

    /// Writes a client's typing route and disposition to the application's log, never the text.
    package static func log(_ event: SecureEntryEvent, by route: ClientTextRoute) {
        switch event {
        case .missingField:
            Log.ui.notice("secure field: a client's text came by \(cases: route) to a cell without its field")
        case .notEditable:
            Log.ui.notice("secure field: a client's text came by \(cases: route) while the field takes none")
        case .accepted(let editing):
            Log.ui.notice("secure field: a client's text came by \(cases: route), editing \(editing, privacy: .public)")
        case .missingEditorNotification:
            Log.ui.notice("secure field: the editor reported no change for a client's insertion; the form is told")
        }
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
