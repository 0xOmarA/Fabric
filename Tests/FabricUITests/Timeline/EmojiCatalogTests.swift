import FabricUI
import Testing

/// The emoji the reaction picker offers (DESIGN.md C50), read from the system's Unicode tables in Slack's categories.
struct EmojiCatalogTests {
    /// Every category is there in Slack's order and none is empty; faces go in Smileys & people and a region's pair in
    /// Flags; a text-style emoji carries U+FE0F so it draws as one; skin-tone modifiers and lone regional indicators are
    /// never offered; a search matches the starts of the names' words, all of them.
    @Test func catalogHoldsSlacksCategoriesAndSearchesNames() {
        // Arrange
        let catalog = EmojiCatalog.shared

        // Act
        let categories = catalog.sections.map(\.category)
        let keys = Dictionary(catalog.sections.map { ($0.category, Set($0.emoji.map(\.key))) }, uniquingKeysWith: { $0.union($1) })
        let every = catalog.sections.flatMap(\.emoji).map(\.key)
        let thumbs = catalog.search("thumbs").map(\.key)
        let smiling = catalog.search("smiling eyes").map(\.name)

        // Assert
        #expect(categories == EmojiCatalog.Category.allCases)
        #expect(catalog.sections.allSatisfy { !$0.emoji.isEmpty })
        #expect(keys[.smileys]?.contains("😀") == true)
        #expect(keys[.flags]?.contains("🇨🇦") == true)
        #expect(every.contains("❤\u{FE0F}") && !every.contains("❤"))
        #expect(!every.contains("🏻") && !every.contains("\u{1F1E6}"))
        #expect(Set(every).count == every.count)
        #expect(thumbs.contains("👍") && thumbs.contains("👎"))
        #expect(!smiling.isEmpty && smiling.allSatisfy { $0.contains("smiling") && $0.contains("eyes") })
        #expect(catalog.search("   ").isEmpty)
    }

    /// A pasted emoji finds itself, with or without U+FE0F, and a skin-tone variant finds its base, as the catalogue
    /// holds no variants; several pasted emoji find each, in their order, once; a digit alone is still a word, and a
    /// sequence the catalogue does not hold (a family joined with U+200D) finds nothing rather than a part of it.
    @Test(arguments: [
        ("👍", ["👍"]), ("👍🏽", ["👍"]), ("❤", ["❤\u{FE0F}"]), ("❤\u{FE0F}", ["❤\u{FE0F}"]), (" 🎉👍🏿🎉 ", ["🎉", "👍"]), ("🇨🇦", ["🇨🇦"]),
        ("👨\u{200D}👩\u{200D}👧", []),
    ])
    func anEmojiCharacterFindsItselfAndAToneFindsItsBase(query: String, expected: [String]) {
        // Arrange
        let catalog = EmojiCatalog.shared

        // Act
        let found = catalog.search(query).map(\.key)

        // Assert
        #expect(found == expected, "\(query.unicodeScalars.map { String($0.value, radix: 16) })")
    }

    /// A digit alone searches the names, as Unicode counts it as an emoji but a person typing it means a word.
    @Test func aDigitAloneSearchesTheNames() {
        // Arrange
        let catalog = EmojiCatalog.shared

        // Act
        let names = catalog.search("1").map(\.name)

        // Assert
        #expect(names.allSatisfy { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix("1") } }, "\(names)")
    }
}
