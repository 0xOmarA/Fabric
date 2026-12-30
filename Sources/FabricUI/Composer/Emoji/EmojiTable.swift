internal import FabricStrings
internal import Foundation

/// The emoji the composer offers (DESIGN.md C50, 3.11.9): the picker's grid and the `:` suggestions both read this one
/// table, generated from emoji-data, the set Slack's own emoji names come from (`scripts/gen-emoji-table.rb`). Every
/// emoji is Unicode text, sent as typed; Slack's `:name:` is how it is found, never what is sent.
///
/// ```swift
/// let party = EmojiTable.entry(named: "tada")             // 🎉, ":tada:"
/// let circles = EmojiTable.search("circle", limit: 50)    // :red_circle:, :white_circle:, ...
/// ```
nonisolated package enum EmojiTable {
    /// Every emoji, in Slack's picker order: section by section, each in the data's order.
    package static let entries: [EmojiEntry] = rows.split(separator: "\n").compactMap(EmojiEntry.init(row:))

    /// The picker accepts the names it prints, the words used in reaction tooltips, or the emoji itself.
    /// Keep this work out of the inline completion path, where the colon already opened the list.
    package static func pickerResults(for query: String) -> [EmojiEntry] {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：")))
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: "_")
        let literal = text.contains(":") ? tonedNames[words.lowercased()] : text
        if let literal, literal.count == 1, literal.first?.isASCII == false, let entry = entry(for: literal) {
            // A literal skin tone is part of what was requested. It does not change the account default.
            if let tone = entry.tones.first(where: { bare($0) == bare(literal) }) {
                return [EmojiEntry(emoji: tone, shortNames: entry.shortNames, section: entry.section,
                                   name: EmojiNames.shortName(of: tone) ?? entry.name, tones: [])]
            }
            return [entry]
        }
        let matches = search(words, limit: entries.count)
        // “pencil” is the name of ✏️, but :pencil: is also a long-standing alias for 📝.
        if input != text, let named = entry(named: words.lowercased()), matches.first != named {
            return [named] + matches.filter { $0 != named }
        }
        return matches
    }

    /// A reaction label can include its skin tone. Those variants aren't separate rows in the picker.
    private static let tonedNames = Dictionary(entries.flatMap(\.tones).compactMap { glyph in
        EmojiNames.shortName(of: glyph).map { ($0.lowercased().replacingOccurrences(of: " ", with: "_"), glyph) }
    }, uniquingKeysWith: { first, _ in first })

    /// The same short names used on reaction pills, once per table rather than on every keystroke.
    private static let reactionNames = entries.map { EmojiNames.shortName(of: $0.emoji)?.lowercased() ?? $0.name }

    /// People often look for what they want to say. These are search hints
    /// only. They never turn a typed :word: into an emoji or name a reaction.
    private static let reactions: [String: (choices: [Int], whole: Bool)] = {
        var words: [String: (choices: [Int], whole: Bool)] = [:]
        for (terms, choices) in [
            ("thank thanks thankyou thx grateful", "🙏🙌❤️"),
            ("highfive", "🙌🙏✋"), ("please", "🙏🥺"),
            ("yes yep agree agreed like", "👍✅"), ("no nope disagree dislike", "👎❌"),
            ("done complete completed approve approved approval", "✅👍"),
            ("check tick checkmark", "✅✔️☑️"),
            ("hi hello hey welcome bye goodbye", "👋"),
            ("celebrate celebration congrats congratulations party yay hooray", "🎉🥳🙌"),
            ("bravo welldone goodjob", "👏🙌"), ("great nice awesome", "🙌👍👏"),
            ("love", "❤️😍🥰"), ("happy", "😊😄😀"), ("sad", "😢😞"),
            ("sorry", "😔🙏"), ("lol haha laugh", "😂🤣😆"),
            ("idea", "💡"), ("mindblown", "🤯"), ("wow", "😮🤯"),
        ] {
            let indices = choices.compactMap { byValue[bare(String($0))] }
            // Offer “tha” for thanks while typing. Wait for a whole word
            // before displacing a shortcode prefix such as “app” for apple.
            for word in terms.split(separator: " ") {
                for length in min(3, word.count)...word.count {
                    let key = String(word.prefix(length))
                    if words[key]?.whole != true { words[key] = (indices, length == word.count) }
                }
            }
        }
        return words
    }()

    /// An exact reaction label or shortcode comes first, then conversational terms,
    /// shortcode prefixes and substrings, and partial Unicode names.
    package static func search(_ text: String, limit: Int, byName: Bool = true) -> [EmojiEntry] {
        ranked(text, limit: limit, byName: byName, scattered: false, recent: []).map(\.entry)
    }

    /// The `:` list's emoji for `text`, each with the short name it was found by: those `search` finds, then those with
    /// a short name holding its letters in order with others between, as Slack's list adds them (`:thu` finds
    /// `:beach_with_umbrella:`), the tightest spread first. Within each kind of match the emoji of `recent`, the account's
    /// most recently used first, come before the rest, as Slack puts the emoji a person uses first.
    package static func suggestions(for text: String, limit: Int, recent: [String] = []) -> [EmojiMatch] {
        ranked(text, limit: limit, byName: false, scattered: true, recent: recent)
    }

    /// Use byte comparisons for the generated ASCII aliases. Unicode descriptions and
    /// typed non-ASCII queries retain Swift's normal character comparisons.
    private struct SearchTerm {
        let value: String
        let ascii: [UInt8]?

        init(_ value: String) {
            self.value = value
            ascii = value.utf8.allSatisfy { $0 < 128 } ? Array(value.utf8) : nil
        }

        func occurs(in text: String) -> Bool {
            guard let ascii, let start = ascii.first, text.utf8.allSatisfy({ $0 < 128 }) else { return text.contains(value) }
            if ascii.count == 1 { return text.utf8.contains(start) }
            var rest = text.utf8[...]
            while rest.count >= ascii.count, let index = rest.firstIndex(of: start) {
                if rest[index...].starts(with: ascii) { return true }
                rest = rest[rest.index(after: index)...]
            }
            return false
        }

        func spread(in name: String) -> Int? {
            guard let ascii, !ascii.isEmpty, name.utf8.allSatisfy({ $0 < 128 && !(UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }) else {
                return EmojiTable.spread(of: value, in: name)
            }
            var first = 0
            var position = 0
            for (offset, byte) in name.utf8.enumerated() where byte == ascii[position] {
                if position == 0 { first = offset }
                position += 1
                if position == ascii.count { return offset - first }
            }
            return nil
        }
    }

    /// The ranked groups behind `search` and `suggestions`.
    private static func ranked(_ text: String, limit: Int, byName: Bool, scattered: Bool, recent: [String]) -> [EmojiMatch] {
        let wanted = text.lowercased()
        guard !wanted.isEmpty, limit > 0 else {
            return []
        }
        let words = byName ? wanted.replacingOccurrences(of: "_", with: " ") : wanted
        let shortcode = SearchTerm(wanted)
        let label = SearchTerm(words)
        func best(_ entry: EmojiEntry, _ rank: (String) -> Int?) -> (name: String, rank: Int)? {
            var result: (name: String, rank: Int)?
            for name in entry.shortNames {
                if let value = rank(name), value < (result?.rank ?? .max) { result = (name, value) }
            }
            return result
        }
        let hints = reactions[wanted.filter { $0 != "_" && $0 != "-" }]
        var groups: [[(match: EmojiMatch, rank: Int)]] = [[], [], [], [], [], [], []]
        for (index, entry) in entries.enumerated() {
            if byName, reactionNames[index] == words {
                groups[0].append((EmojiMatch(entry: entry, name: entry.shortNames.first ?? entry.name), 0))
            } else if entry.shortNames.contains(wanted) {
                groups[0].append((EmojiMatch(entry: entry, name: wanted), 1))
            } else if let hints, let position = hints.choices.firstIndex(of: index) {
                groups[hints.whole ? 1 : 3].append((EmojiMatch(entry: entry, name: entry.shortNames.first ?? entry.name), position))
            } else if let found = best(entry, { $0.hasPrefix(wanted) ? $0.count : nil }) {
                groups[2].append((EmojiMatch(entry: entry, name: found.name), found.rank))
            } else if let found = best(entry, { shortcode.occurs(in: $0) ? $0.count : nil }) {
                groups[4].append((EmojiMatch(entry: entry, name: found.name), found.rank))
            } else if byName, label.occurs(in: entry.name) || label.occurs(in: reactionNames[index]) {
                groups[5].append((EmojiMatch(entry: entry, name: entry.shortNames.first ?? entry.name), 0))
            } else if scattered, let found = best(entry, { name in shortcode.spread(in: name).map { $0 * 1000 + name.count } }) {
                groups[6].append((EmojiMatch(entry: entry, name: found.name), found.rank))
            }
        }
        var used: [String: Int] = [:]
        for (place, value) in recent.enumerated() {
            if let found = entry(for: value), used[found.emoji] == nil { used[found.emoji] = place }
        }
        // Sorting the indices keeps the table's order among matches of one rank.
        let ordered = groups.map { group in
            group.indices.sorted { a, b in
                (used[group[a].match.entry.emoji] ?? .max, group[a].rank, a) < (used[group[b].match.entry.emoji] ?? .max, group[b].rank, b)
            }.map { group[$0].match }
        }
        return Array(ordered.joined().prefix(limit))
    }

    /// The characters `name` spans from the first to the last of `wanted`'s letters, taking each at its first place after
    /// the one before; nil when they are not all there in order.
    private static func spread(of wanted: String, in name: String) -> Int? {
        let offsets = EmojiMatch.scatteredOffsets(of: Array(wanted), in: Array(name))
        guard let first = offsets.first, let last = offsets.last else { return nil }
        return last - first
    }

    /// Index the immutable catalogue once. Keep the first match for aliases and shared variants,
    /// just as a walk in table order does. Recent choices belong to the account, never this index.
    private static let byName = Dictionary(
        entries.indices.flatMap { index in entries[index].shortNames.map { ($0, index) } },
        uniquingKeysWith: { first, _ in first })

    private static func bare(_ value: String) -> [Unicode.Scalar] {
        value.unicodeScalars.filter { $0 != "\u{FE0F}" }
    }

    private static let byValue = Dictionary(
        entries.indices.flatMap { index in
            ([entries[index].emoji] + entries[index].tones).map { (bare($0), index) }
        }, uniquingKeysWith: { first, _ in first })

    /// The emoji one of whose short names is `shortName`.
    package static func entry(named shortName: String) -> EmojiEntry? {
        byName[shortName].map { entries[$0] }
    }

    /// `html` with each web picture of a known emoji, as Slack copies one (`<img alt=":tada:" src="https://…">`), given the
    /// emoji as its `alt`, so the paste reads the emoji instead of its name. Matrix pictures and custom emotes stay.
    package static func resolvingPictures(in html: String) -> String {
        var resolved = ""
        var rest = html[...]
        while let open = rest.range(of: "<img", options: .caseInsensitive), let close = rest[open.upperBound...].firstIndex(of: ">") {
            resolved += rest[..<open.lowerBound]
            resolved += resolvingPicture(String(rest[open.lowerBound...close]))
            rest = rest[rest.index(after: close)...]
        }
        return resolved + rest
    }

    /// One `img` tag with a known emoji's name as its web picture's `alt`, given the emoji instead.
    private static func resolvingPicture(_ tag: String) -> String {
        guard !tag.lowercased().contains("mxc://"), let quote = tag.range(of: "alt=\":", options: .caseInsensitive),
            let end = tag[quote.upperBound...].range(of: ":\""),
            let found = entry(named: tag[quote.upperBound..<end.lowerBound].lowercased())
        else {
            return tag
        }
        return tag.replacingCharacters(in: quote.lowerBound..<end.upperBound, with: "alt=\"\(found.emoji)\"")
    }

    /// The entry drawn as `emoji`, in any tone, with or without its variation selector.
    package static func entry(for emoji: String) -> EmojiEntry? {
        byValue[bare(emoji)].map { entries[$0] }
    }

    /// Frequently Used lists base emoji. A literal toned search must still keep its tone.
    static func baseEntry(for emoji: String) -> EmojiEntry? {
        let key = bare(emoji)
        guard let index = byValue[key], bare(entries[index].emoji) == key else { return nil }
        return entries[index]
    }
}

/// One `:` list emoji and the short name it was found by, which its row shows.
nonisolated package struct EmojiMatch: Sendable, Hashable {
    /// The emoji.
    package let entry: EmojiEntry
    /// The short name that matched.
    package let name: String

    /// The matched name as Slack's row shows it.
    package var shortcode: String { ":\(name):" }

    /// The offsets in `name` of `wanted`'s letters, each at its first place after the one before, without case; empty
    /// when they are not all there in order.
    package static func scatteredOffsets(of wanted: [Character], in name: [Character]) -> [Int] {
        var offsets: [Int] = []
        var next = 0
        for letter in wanted {
            guard let found = name[next...].firstIndex(where: { $0.lowercased() == letter.lowercased() }) else { return [] }
            offsets.append(found)
            next = found + 1
        }
        return offsets
    }
}

/// One emoji of the table.
nonisolated package struct EmojiEntry: Sendable, Hashable {
    /// The emoji, fully qualified.
    package let emoji: String
    /// Its short names, Slack's `:name:`s, the first the one shown.
    package let shortNames: [String]
    /// The picker section it is shown in.
    package let section: EmojiSection
    /// Its Unicode name in lower case, an additional search term and fallback for the reaction label.
    package let name: String
    /// Its five toned forms, lightest first, for an emoji that takes a skin tone; empty otherwise.
    package let tones: [String]

    /// An entry from its parts.
    package init(emoji: String, shortNames: [String], section: EmojiSection, name: String, tones: [String]) {
        self.emoji = emoji
        self.shortNames = shortNames
        self.section = section
        self.name = name
        self.tones = tones
    }

    /// The entry a generated row writes, `emoji|short,names|section|name|tones`; nil for a row that does not parse.
    init?(row: Substring) {
        let fields = row.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 5, let index = Int(fields[2]), let section = EmojiSection(rawValue: index), !fields[0].isEmpty else {
            return nil
        }
        let tones = fields[4].split(separator: " ").map(String.init)
        self.init(
            emoji: String(fields[0]), shortNames: fields[1].split(separator: ",").map(String.init), section: section, name: String(fields[3]),
            tones: tones.count == EmojiSkinTone.toned.count ? tones : [])
    }

    /// Slack's `:name:` for it.
    package var shortcode: String {
        ":\(shortNames.first ?? name):"
    }

    /// The emoji in `tone`: its toned form where it takes one, else the emoji itself.
    package func drawn(in tone: EmojiSkinTone) -> String {
        guard let index = EmojiSkinTone.toned.firstIndex(of: tone), tones.indices.contains(index) else {
            return emoji
        }
        return tones[index]
    }

    /// Use the words a reaction with this glyph will have in the transcript.
    func pickerName(in tone: EmojiSkinTone) -> String {
        EmojiNames.shortName(of: drawn(in: tone)) ?? name
    }
}

/// The picker's sections, in Slack's order (`composer/033`).
nonisolated package enum EmojiSection: Int, CaseIterable, Sendable {
    /// Faces, gestures and people.
    case smileysAndPeople
    /// Animals and plants.
    case nature
    /// Food and drink.
    case foodAndDrink
    /// Travel and places.
    case travelAndPlaces
    /// Sports and activities.
    case activity
    /// Objects.
    case objects
    /// Symbols.
    case symbols
    /// Flags.
    case flags

    /// The section's heading in the grid and its tab's tooltip.
    package var title: String {
        switch self {
        case .smileysAndPeople: L10n.emojiSectionSmileysPeople()
        case .nature: L10n.emojiSectionNature()
        case .foodAndDrink: L10n.emojiSectionFoodDrink()
        case .travelAndPlaces: L10n.emojiSectionTravelPlaces()
        case .activity: L10n.emojiSectionActivity()
        case .objects: L10n.emojiSectionObjects()
        case .symbols: L10n.emojiSectionSymbols()
        case .flags: L10n.emojiSectionFlags()
        }
    }
}

/// The default skin tone the picker draws and inserts emoji in (Slack's Skin Tone, `composer/033`): none leaves every
/// emoji as drawn by default; the other five are Unicode's skin-tone modifiers, lightest first.
nonisolated package enum EmojiSkinTone: Int, CaseIterable, Sendable {
    /// No tone: the emoji's default drawing.
    case none
    /// U+1F3FB.
    case light
    /// U+1F3FC.
    case mediumLight
    /// U+1F3FD.
    case medium
    /// U+1F3FE.
    case mediumDark
    /// U+1F3FF.
    case dark

    /// The five tones, lightest first, in the order of an entry's `tones`.
    package static let toned: [EmojiSkinTone] = [.light, .mediumLight, .medium, .mediumDark, .dark]

    /// The raised hand in this tone, which the picker's Skin Tone button and its choices show.
    package var hand: String {
        EmojiTable.entry(named: "hand")?.drawn(in: self) ?? "\u{270B}"
    }

    /// The tone's name, as VoiceOver reads its choice.
    package var label: String {
        switch self {
        case .none: L10n.emojiToneDefault()
        case .light: L10n.emojiToneLight()
        case .mediumLight: L10n.emojiToneMediumLight()
        case .medium: L10n.emojiToneMedium()
        case .mediumDark: L10n.emojiToneMediumDark()
        case .dark: L10n.emojiToneDark()
        }
    }
}
