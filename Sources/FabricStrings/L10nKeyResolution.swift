// Re-exported because the build enables `MemberImportVisibility`: a file that names `L10nResolver`, `L10nTemplate` or
// `L10nArgument`, or reaches their members, must see their defining module, and every importer of FabricStrings (the
// window's modules and their tests) then does without editing its imports.
@_exported public import FabricStringsBase

/// Every key of the window's list resolves through FabricStringsBase's resolver by its text.
extension L10nKey: L10nKeyed {}

/// The resolver's entries for the window's keys, so a key can be written as `.inviteBody`.
extension L10nResolver {
    /// The template `key` renders from: its accepted translation or its base.
    package func template(for key: L10nKey) -> L10nTemplate {
        template(forKey: key)
    }

    /// The template `key` renders from with `arguments`: its accepted translation, else the base form for the count
    /// among the arguments when the key has plural forms, else its base.
    package func template(for key: L10nKey, arguments: [L10nArgument]) -> L10nTemplate {
        template(forKey: key, arguments: arguments)
    }

    /// `key` formatted with `arguments`, from its translation when it has an accepted one; the generated `L10n`
    /// functions call it.
    package func render(_ key: L10nKey, arguments: [L10nArgument]) -> String {
        render(key: key, arguments: arguments)
    }

    /// The translations of the window's keys this resolver does not use, ordered by key, so tests and diagnostics can
    /// see why a string shows in the base language.
    package var rejections: [L10nRejection] {
        L10nKey.allCases
            .compactMap { key in rejection(of: key).map { L10nRejection(key: key, reason: $0) } }
            .sorted { $0.key.rawValue < $1.key.rawValue }
    }
}

/// A translation that a resolver refuses to use, and why.
package struct L10nRejection: Sendable, Equatable {
    /// What is wrong with a rejected translation.
    package typealias Reason = L10nRejectionReason

    /// The string the translation was for.
    package let key: L10nKey
    /// Why it is unusable.
    package let reason: Reason

    /// A rejection of the translation of `key` for `reason`.
    package init(key: L10nKey, reason: Reason) {
        self.key = key
        self.reason = reason
    }
}
