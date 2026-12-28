internal import FabricCore
package import FabricPresentation
package import Foundation

/// What the list's find field narrows the list to, as Slack's sidebar find does (the reference Slack, 2026-12-05): the
/// conversations whose names, as the list shows them, hold the typed words at the start of a word, whatever their case
/// or accents ("ref" finds "design-reference" and "HANDS" finds "all-hands"; "sign" and "ands" find neither).
/// In a script written without spaces between words, a match may start anywhere in the name.
nonisolated package enum SidebarFind {
    /// The words to find in `typed`: its text without the spaces and new lines around it.
    package static func query(_ typed: String) -> String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The items of `items` whose names match `query`, in their order; all of them for an empty query.
    package static func matching(_ items: [RoomListItem], query: String, locale: Locale) -> [RoomListItem] {
        guard !query.isEmpty else {
            return items
        }
        return items.filter { item in
            matches(RoomListText.title(item.title, locale: locale), query: query, locale: locale)
                || item.directPeer.map { matches($0.rawValue, query: query, locale: locale) } == true
                || item.addresses.contains { matches($0.rawValue, query: query, locale: locale) }
        }
    }

    /// Whether `name` holds `query` at a word's start, ignoring case, accents and width; an empty query matches.
    package static func matches(_ name: String, query: String, locale: Locale) -> Bool {
        guard !query.isEmpty else {
            return true
        }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        var searched = name.startIndex..<name.endIndex
        while let found = name.range(of: query, options: options, range: searched, locale: locale) {
            if found.lowerBound == name.startIndex || !continuesWord(name[name.index(before: found.lowerBound)]) {
                return true
            }
            searched = name.index(after: found.lowerBound)..<name.endIndex
        }
        return false
    }

    /// Whether a match after `character` would start inside a word: after a letter of a cased script or a decimal
    /// digit. Other letters (ideographs, kana, scripts without case) let a match start after them, the ideographs that
    /// also name numbers ("京", "万") among them.
    private static func continuesWord(_ character: Character) -> Bool {
        if character.isLetter {
            return character.isCased
        }
        return character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
    }
}
