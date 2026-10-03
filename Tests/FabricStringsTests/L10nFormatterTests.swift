import FabricCore
import Foundation
import Testing

import FabricStrings

/// The single-pass positional formatter (ES 1.8.13, C98).
struct L10nFormatterTests {
    /// A resolver with no translations, so every string renders from its base.
    private let base = L10nResolver(translations: [:])

    /// Texts that a templating engine, a C formatter, a Markdown pass or an interpolation would rewrite.
    private static let hostileTexts: [String] = [
        "%1$@", "%@", "%2$d %%", "%s%n%x", "\\(name)", "$5 and $10", "{0} {name} ${HOME}", "%1$@%1$@",
        "<b>x</b>", "[a]:[b]", "$$x$$", "%2$@", String(repeating: "((((", count: 25_000),
    ]

    /// C98 (part): user content reaches a template only as an argument, so a name that looks like a
    /// placeholder, a shortcut or an interpolation is shown exactly as it was written.
    @Test(arguments: hostileTexts)
    func userContentIsNeverAFormat(hostile: String) {
        // Arrange
        let sender = UserText(hostile)
        let action = UserText("waved")

        // Act
        let text = L10n.previewEmote(sender: sender, action: action, resolver: base)

        // Assert
        #expect(text == "* \(StringsFixtures.isolated(hostile)) \(StringsFixtures.isolated("waved"))")
    }

    /// C98 (part): a placeholder written inside one argument is never expanded with another argument,
    /// even when a translation reorders the positions.
    @Test func userContentThatNamesAnotherPositionStaysLiteralUnderReordering() {
        // Arrange
        let resolver = L10nResolver(translations: ["previewEmote": "%2$@ <- %1$@"])

        // Act
        let text = L10n.previewEmote(sender: UserText("%2$@"), action: UserText("%1$@"), resolver: resolver)

        // Assert
        #expect(text == "\(StringsFixtures.isolated("%1$@")) <- \(StringsFixtures.isolated("%2$@"))")
    }

    /// C98 (part): text that is not user-authored, such as a file name, is isolated and never formatted.
    @Test func plainTextArgumentsAreInsertedVerbatim() {
        // Arrange
        let fileName = "%@%@ 100%.txt"

        // Act
        let text = L10n.previewFile(fileName: fileName, resolver: base)

        // Assert
        #expect(text == "File: \(StringsFixtures.isolated(fileName))")
    }

    /// Placeholders may be reordered and repeated, and `%%` is a literal percent sign, once the isolates the
    /// formatter adds are removed.
    @Test func positionalFormattingHandlesReorderedAndRepeatedPlaceholders() throws {
        // Arrange
        let templates = ["%2$d of %1$@", "%1$@%1$@", "100%% %1$@ %2$d", "%3$@ %1$@ %2$d", "%1$@"]
        let arguments: [L10nArgument] = [.user(UserText("Ada")), .integer(7), .plain("ledger")]

        // Act
        let ours = try templates.map {
            StringsFixtures.withoutIsolates(L10nFormatter.format(try L10nTemplate(parsing: $0), arguments: arguments))
        }

        // Assert
        #expect(ours == ["7 of Ada", "AdaAda", "100% Ada 7", "ledger Ada 7", "Ada"])
    }

    /// Integers are ASCII digits and are not isolated.
    @Test func integersAreWrittenAsPlainDigits() {
        // Arrange
        let count = 1_234_567

        // Act
        let text = L10n.roomSummary(room: UserText("Ops"), count: count, resolver: base)

        // Assert
        #expect(text == "New messages in \(StringsFixtures.isolated("Ops")): 1234567")
    }

    /// A placeholder with no argument, or an argument of the wrong kind, renders as nothing rather than
    /// failing the whole string.
    @Test func placeholderWithoutAMatchingArgumentRendersAsNothing() throws {
        // Arrange
        let template = try L10nTemplate(parsing: "a %1$@ b %2$d c %3$@ d")

        // Act
        let text = L10nFormatter.format(template, arguments: [.integer(5), .plain("x")])

        // Assert
        #expect(text == "a  b  c  d")
    }

    /// A text argument cannot close its isolate early: a pop with no initiator is removed, so the template
    /// text after it keeps its direction.
    @Test func unmatchedPopIsolateInUserTextCannotCloseItsWrapper() throws {
        // Arrange
        let template = try L10nTemplate(parsing: "<%1$@>")

        // Act
        let text = L10nFormatter.format(template, arguments: [.user(UserText("a\u{2069}b"))])

        // Assert
        #expect(text == "<\u{2068}ab\u{2069}>")
    }

    /// A text argument cannot swallow the template after it: an initiator with no pop is closed before the
    /// wrapper ends, and balanced pairs and embedding controls stay as written.
    @Test func unmatchedInitiatorInUserTextIsClosedBeforeTheWrapperEnds() throws {
        // Arrange
        let template = try L10nTemplate(parsing: "<%1$@>")
        let name = "a\u{2067}b\u{2066}c\u{2069}d\u{202E}e"

        // Act
        let text = L10nFormatter.format(template, arguments: [.user(UserText(name))])

        // Assert
        #expect(text == "<\u{2068}a\u{2067}b\u{2066}c\u{2069}d\u{202E}e\u{2069}\u{2069}>")
    }
}
