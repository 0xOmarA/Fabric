import FabricCore
import Testing

/// The one rule for names other people choose (hostile-input A8) over a table of hostile names: each look-alike of
/// "Alice" (or of another name) has the same key as the name it imitates, names that only resemble each other keep
/// different keys, and what draws nothing or turns the text around is never drawn, while emoji sequences stay whole.
struct DisplayNamesTests {
    /// Names that pass for another, each with the name it imitates and what it tries.
    static let lookAlikes: [(trick: String, name: String, imitates: String)] = [
        ("a zero-width space", "Alice\u{200B}", "Alice"),
        ("a zero-width joiner inside", "Al\u{200D}ice", "Alice"),
        ("a word joiner", "Al\u{2060}ice", "Alice"),
        ("a byte order mark", "\u{FEFF}Alice", "Alice"),
        ("a soft hyphen", "Ali\u{00AD}ce", "Alice"),
        ("a Cyrillic capital A", "\u{0410}lice", "Alice"),
        ("a Cyrillic i", "Al\u{0456}ce", "Alice"),
        ("a Greek capital A", "\u{0391}lice", "Alice"),
        ("a capital I for the l", "AIice", "Alice"),
        ("full-width letters", "\u{FF21}\u{FF4C}\u{FF49}\u{FF43}\u{FF45}", "Alice"),
        ("a right-to-left override", "\u{202E}Alice", "Alice"),
        ("a left-to-right isolate", "\u{2066}Alice\u{2069}", "Alice"),
        ("trailing white space", "Alice  ", "Alice"),
        ("two spaces between words", "Alice  Smith", "Alice Smith"),
        ("a decomposed accent", "E\u{0301}mile", "\u{00C9}mile"),
        ("a Cyrillic er for p", "\u{0440}aypal", "paypal"),
        ("a Hangul filler", "Alice\u{3164}", "Alice"),
    ]

    /// Names that only resemble each other.
    static let distinct: [(String, String)] = [("Alice", "Alicia"), ("Alice", "alice"), ("Bob", "Rob"), ("Émile", "Emile"), ("Alice Smith", "AliceSmith")]

    /// Each look-alike has the key of the name it imitates.
    @Test(arguments: lookAlikes.indices)
    func aLookAlikeHasTheKeyOfTheNameItImitates(_ index: Int) {
        // Arrange
        let row = Self.lookAlikes[index]

        // Act
        let keys = (DisplayNames.key(row.name), DisplayNames.key(row.imitates))
        let alike = DisplayNames.lookAlike(row.name, row.imitates)

        // Assert
        #expect(keys.0 == keys.1, "\(row.trick)")
        #expect(alike, "\(row.trick)")
    }

    /// Names that only resemble each other keep different keys.
    @Test(arguments: distinct.indices)
    func namesThatOnlyResembleEachOtherDiffer(_ index: Int) {
        // Arrange
        let (a, b) = Self.distinct[index]

        // Act
        let keys = (DisplayNames.key(a), DisplayNames.key(b))

        // Assert
        #expect(keys.0 != keys.1, "\(a) / \(b)")
    }

    /// What draws nothing or turns the text around is never drawn: zero-width characters, joiners between letters,
    /// bidirectional controls, line and paragraph separators and controls; an emoji sequence keeps its joiners and
    /// selectors; a name with nothing visible in it has an empty key.
    @Test func invisibleAndDirectionalCharactersAreNeverDrawn() {
        // Arrange
        let cases: [(String, String)] = [
            ("invoice\u{202E}fdp.terminal", "invoicefdp.terminal"),
            ("Al\u{200B}i\u{200C}c\u{200D}e\u{2060}\u{FEFF}", "Alice"),
            ("\u{2067}Alice\u{2069}\u{200E}\u{200F}\u{061C}", "Alice"),
            ("two\nlines\u{2028}and\u{2029}more\u{0007}", "twolinesandmore"),
            ("dev \u{1F469}\u{200D}\u{1F4BB}", "dev \u{1F469}\u{200D}\u{1F4BB}"),
            ("\u{2764}\u{FE0F}\u{200D}\u{1F525}", "\u{2764}\u{FE0F}\u{200D}\u{1F525}"),
            ("\u{1F44B}\u{1F3FD}", "\u{1F44B}\u{1F3FD}"),
            ("\u{05E9}\u{05DC}\u{05D5}\u{05DD}", "\u{05E9}\u{05DC}\u{05D5}\u{05DD}"),
        ]

        // Act
        let drawn = cases.map { DisplayNames.visible($0.0) }
        let emptyKey = DisplayNames.key("\u{200B}\u{2060} \u{202E}")

        // Assert
        #expect(drawn == cases.map(\.1))
        #expect(emptyKey.isEmpty)
    }

    /// On a Mac whose ICU lacks the skeleton function (forced by naming a function the library does not have), names
    /// are still cleaned and compared by the visible name in NFKC with case folded: an invisible character, another
    /// width or another case still collide; a letter of another script no longer does, the fallback's stated limit.
    @Test func withoutTheSystemSkeletonNamesStillCompareCleaned() {
        // Arrange
        let missing = ConfusableSource.symbol("uspoof_getSkeletonUTF8_missing")

        // Act
        let invisible = (DisplayNames.key("Alice\u{200B}", confusables: missing), DisplayNames.key("Alice", confusables: missing))
        let width = (DisplayNames.key("\u{FF21}lice", confusables: missing), DisplayNames.key("Alice", confusables: missing))
        let letterCase = (DisplayNames.key("ALICE", confusables: missing), DisplayNames.key("alice", confusables: missing))
        let script = (DisplayNames.key("\u{0410}lice", confusables: missing), DisplayNames.key("Alice", confusables: missing))
        let system = (DisplayNames.key("\u{0410}lice"), DisplayNames.key("Alice"))

        // Assert
        #expect(invisible.0 == invisible.1)
        #expect(width.0 == width.1)
        #expect(letterCase.0 == letterCase.1)
        #expect(script.0 != script.1)
        #expect(system.0 == system.1)
    }
}
