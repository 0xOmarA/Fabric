package import Foundation
internal import FabricCore
internal import os

/// Chooses the template for each string key: a validated translation when there is one, else the base
/// English template compiled into the binary (ES 1.8.13, C104).
///
/// Translations are validated once, when the resolver is built. A translation is used only if it parses, is
/// not blank and uses exactly the placeholders of its base, so formatting it can never lose an argument,
/// invent one or show nothing. Any other translation is dropped, recorded in `rejections` and logged as a
/// fault, and its key renders from the base. A key missing from a translation falls back silently, and a key
/// the base does not have is ignored. Nothing here throws and nothing can make a string disappear, which is
/// what lets an agent notification rely on it (C104).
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

    /// The accepted translations by key.
    private let translations: [L10nKey: L10nTemplate]

    /// The translations dropped for being unusable, ordered by key, so tests and diagnostics can see why a
    /// string shows in the base language.
    package let rejections: [L10nRejection]

    /// A resolver over one language's table of key to translated template text.
    package init(translations table: [String: String]) {
        let verdicts = table.compactMap { Self.verdict(key: $0.key, text: $0.value) }
        translations = Dictionary(
            uniqueKeysWithValues: verdicts.compactMap { verdict in
                switch verdict {
                case .accepted(let key, let template): (key, template)
                case .rejected: nil
                }
            })
        rejections = verdicts
            .compactMap { verdict in
                switch verdict {
                case .accepted: nil
                case .rejected(let rejection): rejection
                }
            }
            .sorted { $0.key.rawValue < $1.key.rawValue }
        rejections.forEach { rejection in
            Log.ui.fault(
                "translation of \(rejection.key.rawValue, privacy: .public) is not used: \(rejection.reason.logDescription, privacy: .public)"
            )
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
    package func template(for key: L10nKey) -> L10nTemplate {
        translations[key] ?? key.base
    }

    /// The template `key` renders from with `arguments`: its accepted translation, else the base form for the count
    /// among the arguments when the key has plural forms, else its base.
    package func template(for key: L10nKey, arguments: [L10nArgument]) -> L10nTemplate {
        translations[key] ?? key.pluralForms?.template(for: arguments) ?? key.base
    }

    /// `key` formatted with `arguments`, from its translation when it has an accepted one.
    ///
    /// The generated `L10n` functions are the callers; they pass arguments in position order.
    package func render(_ key: L10nKey, arguments: [L10nArgument]) -> String {
        L10nFormatter.format(template(for: key, arguments: arguments), arguments: arguments)
    }

    /// The outcome of checking one entry of a translation table.
    private enum Verdict {
        /// The translation is usable for the key.
        case accepted(L10nKey, L10nTemplate)
        /// The translation is dropped.
        case rejected(L10nRejection)
    }

    /// The verdict on one translation, or `nil` when `key` names no string of the base.
    private static func verdict(key name: String, text: String) -> Verdict? {
        guard let key = L10nKey(rawValue: name) else { return nil }
        switch Result(catching: { () throws(L10nTemplateError) in try L10nTemplate(parsing: text) }) {
        case .failure(let error):
            return .rejected(L10nRejection(key: key, reason: .unparsable(error)))
        case .success(let template) where template.isBlank:
            return .rejected(L10nRejection(key: key, reason: .blank))
        case .success(let template) where template.placeholders != key.base.placeholders:
            return .rejected(L10nRejection(key: key, reason: .placeholdersDiffer))
        case .success(let template):
            return .accepted(key, template)
        }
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
                "the \(language, privacy: .public) strings table cannot be read: \(String(describing: error), privacy: .public)"
            )
            return [:]
        }
    }
}

/// A translation that a resolver refused to use, and why.
package struct L10nRejection: Sendable, Equatable {
    /// The string the translation was for.
    package let key: L10nKey
    /// Why it is unusable.
    package let reason: Reason

    /// A rejection of the translation of `key` for `reason`.
    package init(key: L10nKey, reason: Reason) {
        self.key = key
        self.reason = reason
    }

    /// What is wrong with a rejected translation.
    package enum Reason: Sendable, Equatable {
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
}
