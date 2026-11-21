package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings

/// The kit's plain editor and accessibility cell under their existing names.
package typealias AccessibleTextField = FabricComponents.AccessibleTextField

/// The kit's native cell under its existing name.
package typealias AccessibleTextFieldCell = FabricComponents.AccessibleTextFieldCell

/// The kit's native search cell under its existing name.
package typealias AccessibleSearchFieldCell = FabricComponents.AccessibleSearchFieldCell

/// Configures diagnostics for the existing secure editor.
package class AccessibleSecureField: AccessibleSecureFieldView {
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

/// The recovery entry's limit and refused data retain their existing application-facing names.
package typealias EntryLimit = FabricComponents.EntryLimit

/// A refused field entry that callers may explain with their own wording.
package typealias RefusedEntry = FabricComponents.RefusedEntry

/// The full key export, passed to the import flow without logging it.
package typealias ExportedKeysText = FabricComponents.ExportedKeysText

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
