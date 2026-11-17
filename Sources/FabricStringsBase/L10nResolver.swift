package import Foundation
internal import FabricCore
internal import os
internal import Synchronization

/// A key of a generated key list: its text in the translation tables, its English template and its plural forms.
///
/// The generator writes one key list for the window (`L10nKey` in FabricStrings) and a small one inside each module
/// that shows only a few strings (FabricNotify, FabricAgentRole), each holding only the keys listed for it
/// (`Localization/module-keys`). The resolver keys on the text, so every list resolves through the same translations
/// and a module low in the graph needs only this one, which a new string does not change.
package protocol L10nKeyed: Sendable {
    /// The key in the translation tables.
    var rawValue: String { get }
    /// The English template, compiled into the binary.
    var base: L10nTemplate { get }
    /// The English forms by count; nil for a key that reads the same for every count.
    var pluralForms: L10nPluralForms? { get }
}

/// Chooses the template for each string key: a validated translation when there is one, else the base
/// English template compiled into the binary (ES 1.8.13, C104).
///
/// A translation is used only if it parses, is not blank and uses exactly the placeholders of its base, so
/// formatting it can never lose an argument, invent one or show nothing. Parsing happens once, when the resolver is
/// built; the placeholders are compared with the base of the key that asks, since the key lists are generated above
/// this module. Any other translation is not used, its key renders from the base, and the first time a key meets its
/// unusable translation a fault is logged naming the key and why. A key missing from a translation falls back
/// silently, and a key no list has is never asked for. Nothing here throws and nothing can make a string disappear,
/// which is what lets an agent notification rely on it (C104).
///
/// The generated `L10n` functions take a resolver and default to `main`; tests and the notification
/// checks of every locale pass their own.
///
/// ```swift
/// let resolver = L10nResolver(translations: ["inviteBody": "%1$@ vous a invité"])
/// let text = L10n.inviteBody(inviter: UserText("Ada"), resolver: resolver)
/// ```
package struct L10nResolver: Sendable {
    /// The resolver for the translations in the main bundle, in the language the user prefers.
    package static let main = L10nResolver(bundle: .main)

    /// The translations by key text, parsed.
    private let translations: [String: Translation]

    /// The keys whose unusable translation was already logged.
    private let reported = ReportedKeys()

    /// A resolver over one language's table of key to translated template text.
    package init(translations table: [String: String]) {
        translations = table.mapValues { text -> Translation in
            switch Result(catching: { () throws(L10nTemplateError) in try L10nTemplate(parsing: text) }) {
            case .failure(let error): .unusable(.unparsable(error))
            case .success(let template) where template.isBlank: .unusable(.blank)
            case .success(let template): .parsed(template)
            }
        }
    }

    /// A resolver over the `Localizable.strings` of the language `bundle` offers that best matches
    /// `preferredLanguages`, or the user's own preferences when that is `nil`.
    ///
    /// A bundle without that language and a table that cannot be read both give a resolver that uses the base for
    /// every key. So does the base language itself: its strings and their plural forms are compiled in, and the
    /// bundle's English table is a copy of the base strings without the forms (`scripts/bundle.sh`), which would
    /// otherwise put "1 conversations" back.
    package init(bundle: Bundle, preferredLanguages: [String]? = nil) {
        self.init(translations: Self.table(in: bundle, preferredLanguages: preferredLanguages))
    }

    /// The template `key` renders from: its accepted translation or its base.
    package func template(forKey key: some L10nKeyed) -> L10nTemplate {
        accepted(key) ?? key.base
    }

    /// The template `key` renders from with `arguments`: its accepted translation, else the base form for the count
    /// among the arguments when the key has plural forms, else its base.
    package func template(forKey key: some L10nKeyed, arguments: [L10nArgument]) -> L10nTemplate {
        accepted(key) ?? key.pluralForms?.template(for: arguments) ?? key.base
    }

    /// `key` formatted with `arguments`, from its translation when it has an accepted one.
    ///
    /// The generated `L10n` functions are the callers; they pass arguments in position order.
    package func render(key: some L10nKeyed, arguments: [L10nArgument]) -> String {
        L10nFormatter.format(template(forKey: key, arguments: arguments), arguments: arguments)
    }

    /// Why the translation of `key` is not used, or nil when it has none or it is used.
    package func rejection(of key: some L10nKeyed) -> L10nRejectionReason? {
        switch translations[key.rawValue] {
        case nil: nil
        case .unusable(let reason): reason
        case .parsed(let template): template.placeholders == key.base.placeholders ? nil : .placeholdersDiffer
        }
    }

    /// The translation of `key` when it is usable for it; an unusable one is logged the first time.
    private func accepted(_ key: some L10nKeyed) -> L10nTemplate? {
        guard let translation = translations[key.rawValue] else { return nil }
        if case .parsed(let template) = translation, template.placeholders == key.base.placeholders {
            return template
        }
        if let reason = rejection(of: key), reported.first(key.rawValue) {
            Log.ui.fault("translation of \(key.rawValue, privacy: .public) is not used: \(reason.logDescription, privacy: .public)")
        }
        return nil
    }

    /// One entry of a translation table after parsing.
    private enum Translation: Sendable {
        /// The text parsed and is not blank; whether its placeholders fit is the asking key's to tell.
        case parsed(L10nTemplate)
        /// The text cannot be used for any key.
        case unusable(L10nRejectionReason)
    }

    /// The language of `Localization/en.strings`, whose strings are compiled in and never read from a bundle.
    private static let baseLanguage = "en"

    /// The table of the best matching language of `bundle`, empty when there is none, it is the base language or it
    /// cannot be read.
    private static func table(in bundle: Bundle, preferredLanguages: [String]?) -> [String: String] {
        guard
            let language = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: preferredLanguages)
                .first,
            language != baseLanguage,
            let url = bundle.url(
                forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language)
        else { return [:] }
        do {
            return try L10nTable.contents(of: url)
        } catch {
            Log.ui.fault(
                "the \(language, privacy: .public) strings table cannot be read: \(cases: error)"
            )
            return [:]
        }
    }
}

/// The keys a resolver has logged an unusable translation for, shared by its copies.
private final class ReportedKeys: Sendable {
    /// The key texts logged so far.
    private let keys = Mutex<Set<String>>([])

    /// Whether `key` is reported here for the first time; it counts as reported from now on.
    func first(_ key: String) -> Bool {
        keys.withLock { $0.insert(key).inserted }
    }
}

/// What is wrong with a translation the resolver does not use.
package enum L10nRejectionReason: Sendable, Equatable {
    /// The text contains a percent sign that is not `%%`, `%N$@` or `%N$d`.
    case unparsable(L10nTemplateError)
    /// The text uses different placeholders than the base string, so an argument would be lost or missing.
    case placeholdersDiffer
    /// The text would show nothing.
    case blank

    /// A fixed description for the fault line; it never contains the translated text.
    fileprivate var logDescription: String {
        switch self {
        case .unparsable(.danglingPercent): "the text ends with a lone percent sign"
        case .unparsable(.unsupportedSpecifier): "the text has a percent sign that is not a supported placeholder"
        case .placeholdersDiffer: "its placeholders differ from the base string"
        case .blank: "the text is blank"
        }
    }
}
