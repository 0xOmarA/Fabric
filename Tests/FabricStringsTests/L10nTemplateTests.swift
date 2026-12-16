import Testing

import FabricStrings

/// Parsing of translated templates.
struct L10nTemplateTests {
    /// The generator resolves escapes before emitting the template.
    @Test func literalTextKeepsPlaceholderSpelling() throws {
        // Arrange
        let expected = try L10nTemplate(parsing: "Use %%1$@")

        // Act
        let template = L10nTemplate.literal("Use %1$@")

        // Assert
        #expect(template == expected)
        #expect(template.placeholders.isEmpty)
    }

    /// One malformed translation and the error it must produce.
    struct Malformed: Sendable, CustomTestStringConvertible {
        /// The translation text.
        let text: String
        /// The error parsing must throw.
        let error: L10nTemplateError

        /// The text, so a failing case names its input.
        var testDescription: String { text }
    }

    /// Texts that a C formatter would read but the grammar does not allow.
    private static let malformed: [Malformed] = [
        Malformed(text: "%", error: .danglingPercent),
        Malformed(text: "100%", error: .danglingPercent),
        Malformed(text: "%s", error: .unsupportedSpecifier("s")),
        Malformed(text: "%@", error: .unsupportedSpecifier("@")),
        Malformed(text: "%1@", error: .unsupportedSpecifier("1@")),
        Malformed(text: "%1$s", error: .unsupportedSpecifier("1$s")),
        Malformed(text: "%0$@", error: .unsupportedSpecifier("0$@")),
        Malformed(text: "%100$@", error: .unsupportedSpecifier("100$@")),
        Malformed(text: "%1$", error: .unsupportedSpecifier("1$")),
        Malformed(text: "%1$ld", error: .unsupportedSpecifier("1$ld")),
        Malformed(text: "%-1$@", error: .unsupportedSpecifier("-1$@")),
    ]

    /// Anything other than `%%`, `%N$@` and `%N$d` is refused with the offending text, so the resolver can
    /// fall back to the base string.
    @Test(arguments: malformed)
    func refusesPercentSequencesOutsideTheGrammar(case malformed: Malformed) {
        // Arrange
        let text = malformed.text

        // Act
        let parse = { try L10nTemplate(parsing: text) }

        // Assert
        #expect(throws: malformed.error, performing: parse)
    }

    /// Literals, both kinds of placeholder and the `%%` escape come out as the segments they spell.
    @Test func parsesLiteralsPlaceholdersAndEscapedPercent() throws {
        // Arrange
        let text = "a%1$@b%2$d 100%% %%1$@"

        // Act
        let template = try L10nTemplate(parsing: text)

        // Assert
        #expect(
            template.segments == [
                .literal("a"),
                .placeholder(L10nPlaceholder(position: .p1, kind: .text)),
                .literal("b"),
                .placeholder(L10nPlaceholder(position: .p2, kind: .integer)),
                .literal(" 100% %1$@"),
            ])
    }

    /// A template made only of whitespace is blank and one with a placeholder is not.
    @Test func blankTemplatesAreThoseWithoutPlaceholdersOrVisibleText() throws {
        // Arrange
        let texts = ["", "  \n", "%%", "%1$@", "x"]

        // Act
        let blank = try texts.map { try L10nTemplate(parsing: $0).isBlank }

        // Assert
        #expect(blank == [true, true, false, false, false])
    }

    /// Positions of two digits parse and are kept.
    @Test func parsesTwoDigitPositions() throws {
        // Arrange
        let text = "%12$@%99$d"

        // Act
        let template = try L10nTemplate(parsing: text)

        // Assert
        #expect(
            template.placeholders == [
                L10nPlaceholder(position: .p12, kind: .text), L10nPlaceholder(position: .p99, kind: .integer),
            ])
    }

    /// Only 1 to 99 name a position, so the extremes of `Int` cannot be built into one.
    @Test func positionsOutsideTheGrammarCannotBeBuilt() {
        // Arrange
        let raw = [Int.min, -1, 0, 1, 99, 100, Int.max]

        // Act
        let positions = raw.map { L10nPosition(rawValue: $0) }

        // Assert
        #expect(positions == [nil, nil, nil, .p1, .p99, nil, nil])
    }

    /// Every position maps to its own zero-based argument index, from 0 to 98.
    @Test func positionIndexesAreZeroBasedAndContiguous() {
        // Arrange
        let expected = Array(0...98)

        // Act
        let indexes = L10nPosition.allCases.map(\.index)

        // Assert
        #expect(indexes == expected)
    }

    /// A placeholder at the last position with no argument renders as nothing instead of failing.
    @Test func lastPositionWithoutArgumentsRendersNothing() throws {
        // Arrange
        let template = try L10nTemplate(parsing: "a%99$@b")

        // Act
        let text = L10nFormatter.format(template, arguments: [])

        // Assert
        #expect(text == "ab")
    }
}
