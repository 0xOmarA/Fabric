internal import FabricStrings

/// The names a reaction is called by (DESIGN.md C49, "Naming"): an emoji by its Unicode short name in title case, as
/// VoiceOver speaks it ("Party Popper", "Red Heart"); any other text key by the text in quotes ("“+1”"). The tooltip
/// and VoiceOver use the same names. The emoji's names are CLDR's, generated from Unicode's emoji-test.txt
/// (`scripts/gen-emoji-names.rb`).
///
/// ```swift
/// EmojiNames.reaction("🎉")      // "Party Popper"
/// EmojiNames.reaction("❤️")      // "Red Heart"
/// EmojiNames.reaction("+1")      // "“+1”"
/// ```
nonisolated package enum EmojiNames {
    /// Every emoji's short name, keyed by the emoji without U+FE0F.
    private static let table: [String: String] = Dictionary(
        rows.split(separator: "\n").compactMap { row -> (String, String)? in
            /// The emoji and its name.
            let fields = row.split(separator: "|", maxSplits: 1)
            guard fields.count == 2 else {
                return nil
            }
            return (String(fields[0]), String(fields[1]))
        },
        uniquingKeysWith: { first, _ in first })

    /// The short name of `emoji` as the table writes it ("party popper"), matched without variation selectors; nil for
    /// text that is not one emoji of the table.
    package static func shortName(of emoji: String) -> String? {
        table[String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0.value != 0xFE0F }))]
    }

    /// The name of the reaction `key`: an emoji's short name in title case, else the key in quotes.
    package static func reaction(_ key: String) -> String {
        guard let name = shortName(of: key) else {
            return L10n.reactionTextKey(key: key)
        }
        return titleCased(name)
    }

    /// `name` with the first letter of each word in upper case and the rest as written ("flag: Canada" stays
    /// "Flag: Canada", "t-shirt" becomes "T-shirt").
    static func titleCased(_ name: String) -> String {
        name.split(separator: " ", omittingEmptySubsequences: false).map { word in
            word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }
}
