/// One entry of the SAS emoji table (spec `data-definitions/sas-emoji.json`): the emoji, its English name
/// and the spec's translations of the name.
///
/// The table itself is generated Swift (`SasEmojiTable.generated.swift`, backbone G7: no resources), checked
/// against the spec's JSON by `sasEmojiTableMatchesTheSpecDefinition`. The verification sheet shows the
/// emoji with `name(preferring:)` for the user's languages, as the spec asks clients to.
///
/// ```swift
/// let label = code.emoji.map { "\($0.emoji) \($0.name(preferring: Locale.preferredLanguages))" }
/// ```
package struct SasEmoji: Sendable, Hashable {
    /// The six-bit value this emoji stands for, 0 to 63.
    package let number: Int
    /// The emoji as a string (some carry a variation selector).
    package let emoji: String
    /// The English name from the spec.
    package let name: String
    /// The spec's translations of the name, keyed by the JSON's locale identifiers (`de`, `pt_BR`,
    /// `zh_Hans`, `nb_NO`).
    package let translations: [String: String]

    /// An entry of the generated table.
    package init(number: Int, emoji: String, name: String, translations: [String: String]) {
        self.number = number
        self.emoji = emoji
        self.name = name
        self.translations = translations
    }

    /// The name in the first of `languages` (BCP 47 identifiers such as `pt-BR` or `zh-Hans-CN`, most
    /// preferred first) that has a translation, else the English name. English is the table's base text, which has no
    /// entry of its own: a preferred English (`en`, `en-GB`) without its own translation is the base name, so a Mac set to
    /// English then Arabic shows English names, never the second language's.
    ///
    /// For each language the full identifier is tried, then shorter prefixes (`zh_Hans_CN`, `zh_Hans`, `zh`),
    /// then any translation of the same base language (`nb` finds `nb_NO`).
    package func name(preferring languages: [String]) -> String {
        for language in languages {
            if let translated = translation(for: language) {
                return translated
            }
            if language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased() == "en" {
                return name
            }
        }
        return name
    }

    /// The translation that best matches one language identifier.
    private func translation(for language: String) -> String? {
        let components = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        let prefixes = (0..<components.count).reversed().map { components[0...$0].joined(separator: "_") }
        let exact = prefixes.lazy.compactMap { translations[$0] }.first
        let base = components.first.flatMap { language in
            translations.keys.sorted().first { $0.split(separator: "_").first.map(String.init) == language }
        }
        return exact ?? base.flatMap { translations[$0] }
    }
}
