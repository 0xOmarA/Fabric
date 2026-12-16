import Testing

import FabricStrings

/// Parsing of translated templates.
struct L10nTemplateTests {
    /// The generator resolves escapes before emitting the template.
    @Test func literalTextKeepsPlaceholderSpelling() throws {
        let expected = try L10nTemplate(parsing: "Use %%1$@")

        let template = L10nTemplate.literal("Use %1$@")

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
        let text = malformed.text

        let parse = { try L10nTemplate(parsing: text) }

        #expect(throws: malformed.error, performing: parse)
    }

    /// Literals, both kinds of placeholder and the `%%` escape come out as the segments they spell.
    @Test func parsesLiteralsPlaceholdersAndEscapedPercent() throws {
        let text = "a%1$@b%2$d 100%% %%1$@"

        let template = try L10nTemplate(parsing: text)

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
        let texts = ["", "  \n", "%%", "%1$@", "x"]

        let blank = try texts.map { try L10nTemplate(parsing: $0).isBlank }

        #expect(blank == [true, true, false, false, false])
    }

    /// Positions of two digits parse and are kept.
    @Test func parsesTwoDigitPositions() throws {
        let text = "%12$@%99$d"

        let template = try L10nTemplate(parsing: text)

        #expect(
            template.placeholders == [
                L10nPlaceholder(position: .p12, kind: .text), L10nPlaceholder(position: .p99, kind: .integer),
            ])
    }

    /// Only 1 to 99 name a position, so the extremes of `Int` cannot be built into one.
    @Test func positionsOutsideTheGrammarCannotBeBuilt() {
        let raw = [Int.min, -1, 0, 1, 99, 100, Int.max]

        let positions = raw.map { L10nPosition(rawValue: $0) }

        #expect(positions == [nil, nil, nil, .p1, .p99, nil, nil])
    }

    /// Every position maps to its own zero-based argument index, from 0 to 98.
    @Test func positionIndexesAreZeroBasedAndContiguous() {
        let expected = Array(0...98)

        let indexes = L10nPosition.allCases.map(\.index)

        #expect(indexes == expected)
    }

    /// A placeholder at the last position with no argument renders as nothing instead of failing.
    @Test func lastPositionWithoutArgumentsRendersNothing() throws {
        let template = try L10nTemplate(parsing: "a%99$@b")

        let text = L10nFormatter.format(template, arguments: [])

        #expect(text == "ab")
    }
}
