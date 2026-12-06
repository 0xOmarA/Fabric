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

    /// The emoji whose short names hold `text`, at most `limit`: a short name equal to it first, then those starting with
    /// it, then those holding it elsewhere, the shortest matching name first within each, as Slack's `:` list orders them
    /// (`:wa` gives `:wave:`, `:watch:`, `:waffle:`); then, `byName`, those whose Unicode name holds it, in the table's
    /// order. Letters are compared without case; an empty text matches nothing.
    package static func search(_ text: String, limit: Int, byName: Bool = true) -> [EmojiEntry] {
        let wanted = text.lowercased()
        guard !wanted.isEmpty, limit > 0 else {
            return []
        }
        var groups: [[(entry: EmojiEntry, length: Int)]] = [[], [], [], []]
        for entry in entries {
            if entry.shortNames.contains(wanted) {
                groups[0].append((entry, wanted.count))
            } else if let length = entry.shortNames.filter({ $0.hasPrefix(wanted) }).map(\.count).min() {
                groups[1].append((entry, length))
            } else if let length = entry.shortNames.filter({ $0.contains(wanted) }).map(\.count).min() {
                groups[2].append((entry, length))
            } else if byName, entry.name.contains(wanted) {
                groups[3].append((entry, 0))
            }
        }
        // Sorting the indices keeps the table's order among names of one length.
        let ordered = groups.map { group in
            group.indices.sorted { (group[$0].length, $0) < (group[$1].length, $1) }.map { group[$0].entry }
        }
        return Array(ordered.joined().prefix(limit))
    }

    /// The emoji one of whose short names is `shortName`.
    package static func entry(named shortName: String) -> EmojiEntry? {
        entries.first { $0.shortNames.contains(shortName) }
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
        func bare(_ text: String) -> [Unicode.Scalar] { text.unicodeScalars.filter { $0 != "\u{FE0F}" } }
        let wanted = bare(emoji)
        return entries.first { entry in ([entry.emoji] + entry.tones).contains { bare($0) == wanted } }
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
    /// Its Unicode name in lower case, which VoiceOver reads and a search also matches.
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
