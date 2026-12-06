internal import Foundation

/// The emoji the reaction picker offers (DESIGN.md C50, Slack's picker, `message-actions/053`, `056`), in Slack's
/// categories, read from the system's Unicode tables rather than a list of Fabric's own: every scalar the emoji ranges
/// hold that draws as an emoji by default, and the text-style ones that take U+FE0F to draw as emoji (❤️), each with its
/// Unicode name for search; skin-tone modifiers and lone regional indicators are left out, and the flags are the
/// regions' pairs.
///
/// ```swift
/// let found = EmojiCatalog.shared.search("thumbs")   // 👍, 👎
/// ```
nonisolated package struct EmojiCatalog: Sendable {
    /// One emoji: what it inserts and its name.
    package struct Emoji: Sendable, Hashable {
        /// The emoji, with U+FE0F where its base would otherwise draw as text.
        package let key: String
        /// Its lower-case Unicode name ("thumbs up sign"), or "flag: Canada" for a flag.
        package let name: String
    }

    /// Slack's categories, in its strip's order (`message-actions/053`); Frequently used is the picker's own.
    package enum Category: String, Sendable, CaseIterable {
        /// Smileys & people.
        case smileys
        /// Nature.
        case nature
        /// Food & drink.
        case food
        /// Activity.
        case activity
        /// Travel & places.
        case travel
        /// Objects.
        case objects
        /// Symbols.
        case symbols
        /// Flags.
        case flags
    }

    /// The emoji of every category, in order.
    package let sections: [(category: Category, emoji: [Emoji])]
    /// The catalogue's emoji by their keys without U+FE0F.
    private let byBareKey: [String: Emoji]

    /// The catalogue read from the running system's Unicode tables, built once.
    package static let shared = EmojiCatalog()

    /// Reads the catalogue.
    init() {
        var byCategory: [Category: [Emoji]] = [:]
        var seen: Set<UInt32> = []
        for range in Self.ranges {
            for value in range.values where seen.insert(value).inserted {
                guard let scalar = Unicode.Scalar(value), let emoji = Self.emoji(of: scalar) else {
                    continue
                }
                byCategory[range.category, default: []].append(emoji)
            }
        }
        byCategory[.flags, default: []].append(contentsOf: Self.flags())
        sections = Category.allCases.compactMap { category in
            byCategory[category].map { (category, $0) }
        }
        byBareKey = Dictionary(sections.flatMap(\.emoji).map { (Self.bare($0.key), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The emoji `query` finds, as Slack's picker finds them: first those whose Slack short name is the query ("wave" finds
    /// 👋, "thumbsup" 👍), then those with a short name starting with it, then those with a short name whose words start
    /// with the query's words, then those whose Unicode names have a word starting with every word of it, each group in
    /// catalogue order and each emoji once; none for a blank query. A query of emoji characters themselves (pasted, as a
    /// person finds one they saw) finds each of them instead, in the query's order: an emoji finds itself with or without
    /// U+FE0F, and a skin-tone variant finds its base ("👍🏽" finds 👍), as the catalogue holds no variants.
    package func search(_ query: String) -> [Emoji] {
        let characters = query.filter { !$0.isWhitespace }
        if !characters.isEmpty, characters.allSatisfy(Self.drawsAsEmoji) {
            return searchNames(query)
        }
        let words = Self.words(of: query)
        guard !words.isEmpty else {
            return []
        }
        let joined = words.joined(separator: "_")
        var groups: [[Emoji]] = [[], [], []]
        for entry in EmojiTable.entries {
            let rank: Int? =
                if entry.shortNames.contains(joined) {
                    0
                } else if entry.shortNames.contains(where: { $0.hasPrefix(joined) }) {
                    1
                } else if entry.shortNames.contains(where: { name in
                    let parts = name.split(whereSeparator: { $0 == "_" || $0 == "-" })
                    return words.allSatisfy { word in parts.contains { $0.hasPrefix(word) } }
                }) {
                    2
                } else {
                    nil
                }
            if let rank {
                let bare = Self.bare(entry.emoji)
                groups[rank].append(byBareKey[bare] ?? Emoji(key: entry.emoji, name: entry.name))
            }
        }
        var seen: Set<String> = []
        return (groups.joined() + searchNames(query)).filter { seen.insert(Self.bare($0.key)).inserted }
    }

    /// The query's words: split at spaces, colons and underscores, in lower case.
    private static func words(of query: String) -> [String] {
        query.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == ":" || $0 == "_" }).map(String.init)
    }


    /// The emoji whose Unicode names have a word starting with every word of `query`, or the pasted emoji it holds.
    private func searchNames(_ query: String) -> [Emoji] {
        let characters = query.filter { !$0.isWhitespace }
        if !characters.isEmpty, characters.allSatisfy(Self.drawsAsEmoji) {
            var found: [Emoji] = []
            for character in characters {
                if let emoji = self.emoji(matching: character), !found.contains(emoji) {
                    found.append(emoji)
                }
            }
            return found
        }
        let words = Self.words(of: query)
        guard !words.isEmpty else {
            return []
        }
        return sections.flatMap(\.emoji).filter { emoji in
            let names = emoji.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return words.allSatisfy { word in names.contains { $0.hasPrefix(word) } }
        }
    }

    /// The catalogue's emoji `character` is, or the base of a skin-tone variant: compared without U+FE0F and without
    /// skin-tone modifiers; nil for a sequence the catalogue does not hold (a family joined with U+200D, a keycap).
    func emoji(matching character: Character) -> Emoji? {
        let base = Self.bare(String(character))
        guard !base.isEmpty else {
            return nil
        }
        return sections.lazy.flatMap(\.emoji).first { Self.bare($0.key) == base }
    }

    /// `text` without U+FE0F and without skin-tone modifiers.
    static func bare(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value != 0xFE0F && !$0.properties.isEmojiModifier }))
    }

    /// Whether `character` is an emoji: a scalar Unicode counts as one outside ASCII ("❤" without U+FE0F too), or one
    /// U+FE0F or a skin-tone modifier makes one. A digit, "#" or "*" alone (Unicode counts them as emoji) is a word to
    /// search for.
    static func drawsAsEmoji(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (scalar.properties.isEmoji && !scalar.isASCII) || scalar.value == 0xFE0F || scalar.properties.isEmojiModifier
        }
    }

    /// The name of `key` when the catalogue holds it.
    package func name(of key: String) -> String? {
        let bare = key.replacingOccurrences(of: "\u{FE0F}", with: "")
        return sections.lazy.flatMap(\.emoji).first { $0.key == key || $0.key.replacingOccurrences(of: "\u{FE0F}", with: "") == bare }?.name
    }

    /// The emoji of `scalar`: by itself when it draws as an emoji by default, with U+FE0F when it is an emoji that
    /// draws as text by default; nil for a modifier, a regional indicator, an unassigned point and anything else.
    static func emoji(of scalar: Unicode.Scalar) -> Emoji? {
        let properties = scalar.properties
        guard properties.isEmoji, !properties.isEmojiModifier, !(0x1F1E6...0x1F1FF).contains(scalar.value), let name = properties.name else {
            return nil
        }
        let key = properties.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}"
        return Emoji(key: key, name: name.lowercased())
    }

    /// Every region's flag, by its two-letter code, named "flag: <region>".
    static func flags() -> [Emoji] {
        let english = Locale(identifier: "en_US")
        return Locale.Region.isoRegions.compactMap { region -> Emoji? in
            let code = region.identifier
            guard code.count == 2, code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }), let name = english.localizedString(forRegionCode: code) else {
                return nil
            }
            let key = String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
            return Emoji(key: key, name: "flag: \(name.lowercased())")
        }.sorted { $0.name < $1.name }
    }

    /// A span of code points and the category its emoji go in; a code point two spans hold goes in the first's.
    struct Span: Sendable {
        /// The category.
        let category: Category
        /// The code points.
        let values: ClosedRange<UInt32>
    }

    /// Unicode's emoji blocks sorted into Slack's categories.
    static let ranges: [Span] = [
        Span(category: .smileys, values: 0x1F600...0x1F64F),
        Span(category: .smileys, values: 0x1F910...0x1F92F),
        Span(category: .smileys, values: 0x1F970...0x1F97A),
        Span(category: .smileys, values: 0x1F9D0...0x1F9DF),
        Span(category: .smileys, values: 0x1FAE0...0x1FAFF),
        Span(category: .smileys, values: 0x1F440...0x1F487),
        Span(category: .smileys, values: 0x1F48B...0x1F48F),
        Span(category: .smileys, values: 0x1F590...0x1F596),
        Span(category: .smileys, values: 0x1F930...0x1F939),
        Span(category: .smileys, values: 0x1F9B0...0x1F9BB),
        Span(category: .nature, values: 0x1F400...0x1F43F),
        Span(category: .nature, values: 0x1F980...0x1F9AE),
        Span(category: .nature, values: 0x1FAB0...0x1FABF),
        Span(category: .nature, values: 0x1F330...0x1F344),
        Span(category: .nature, values: 0x1F490...0x1F490),
        Span(category: .nature, values: 0x1F300...0x1F31F),
        Span(category: .nature, values: 0x2600...0x2604),
        Span(category: .food, values: 0x1F345...0x1F37F),
        Span(category: .food, values: 0x1F950...0x1F96F),
        Span(category: .food, values: 0x1F9C0...0x1F9CF),
        Span(category: .food, values: 0x1FAD0...0x1FADF),
        Span(category: .activity, values: 0x1F380...0x1F3D3),
        Span(category: .activity, values: 0x1F93A...0x1F94F),
        Span(category: .activity, values: 0x1FA80...0x1FA8F),
        Span(category: .activity, values: 0x26BD...0x26BE),
        Span(category: .travel, values: 0x1F680...0x1F6FF),
        Span(category: .travel, values: 0x1F3D4...0x1F3F0),
        Span(category: .travel, values: 0x1F5FA...0x1F5FF),
        Span(category: .travel, values: 0x1F320...0x1F32C),
        Span(category: .objects, values: 0x1F4A0...0x1F4FF),
        Span(category: .objects, values: 0x1F500...0x1F53D),
        Span(category: .objects, values: 0x1F546...0x1F5F9),
        Span(category: .objects, values: 0x1F9E0...0x1F9FF),
        Span(category: .objects, values: 0x1FA70...0x1FA7F),
        Span(category: .objects, values: 0x1FA90...0x1FAAF),
        Span(category: .objects, values: 0x231A...0x23FA),
        Span(category: .symbols, values: 0x2190...0x21FF),
        Span(category: .symbols, values: 0x2605...0x27BF),
        Span(category: .symbols, values: 0x2900...0x2BFF),
        Span(category: .symbols, values: 0x1F170...0x1F251),
        Span(category: .symbols, values: 0x1F7E0...0x1F7EB),
    ]
}
