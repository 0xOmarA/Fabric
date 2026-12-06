import FabricCore
import Testing

@testable import FabricRichText

/// Bidirectional isolation, emoji-only detection, grapheme truncation and mention extraction (ES 1.7.4,
/// 1.7.5, RENDER-08, RENDER-09).
struct TextRulesTests {
    /// Inserted user text is wrapped in FSI…PDI; an unmatched PDI is dropped and an unmatched isolate closed,
    /// so nothing leaks out of the wrapper (RENDER-09).
    @Test(arguments: [
        ["abc", "\u{2068}abc\u{2069}"],
        ["\u{5E9}\u{5DC}\u{5D5}\u{5DD}", "\u{2068}\u{5E9}\u{5DC}\u{5D5}\u{5DD}\u{2069}"],
        ["evil\u{2069} tail", "\u{2068}evil tail\u{2069}"],
        ["open\u{2067}rest", "\u{2068}open\u{2067}rest\u{2069}\u{2069}"],
    ])
    func userTextIsIsolatedWithBalancedControls(_ pair: [String]) {
        // Arrange
        let text = UserText(pair[0])

        // Act
        let isolated = BidiIsolation.isolate(text)

        // Assert
        #expect(isolated.revealForDisplay().unicodeScalars.elementsEqual(pair[1].unicodeScalars))
    }

    /// A paragraph takes the direction of its first strong character outside isolates.
    @Test func paragraphDirectionFollowsTheFirstStrongCharacter() {
        // Arrange
        let texts = ["123 \u{5E9}\u{5DC}\u{5D5}\u{5DD} abc", "123 abc \u{5E9}", "123 ...", "\u{2068}\u{5E9}\u{2069} abc", "\u{627}\u{644}"]

        // Act
        let directions = texts.map(BidiIsolation.paragraphDirection(of:))

        // Assert
        #expect(directions == [.rightToLeft, .leftToRight, .neutral, .leftToRight, .rightToLeft])
    }

    /// Emoji-only messages of up to 23 clusters, Slack's limit, render large; anything else does not (RENDER-08).
    @Test(arguments: [
        ["\u{1F600}", "1"], ["\u{1F44D}\u{1F3FD} \u{1F44D}\u{1F3FD}", "2"], ["\u{2764}\u{FE0F}", "1"], ["1\u{FE0F}\u{20E3}", "1"],
        ["\u{1F1E9}\u{1F1EA}", "1"], ["\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}", "1"],
        ["\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "1"], [String(repeating: "\u{1F600}", count: 23), "23"],
        [String(repeating: "\u{1F600}", count: 24), "mixed"], ["\u{1F600} a", "mixed"], ["1", "mixed"], ["\u{A9}", "mixed"],
        ["\u{A9}\u{FE0F}", "1"], ["", "mixed"],
    ])
    func emojiOnlyMessagesAreDetectedByUnicodeProperties(_ pair: [String]) {
        // Arrange
        let document = RichContent.document(plainBody: pair[0])

        // Act
        let classification = EmojiClassifier.classify(document)

        // Assert
        let expected: EmojiClassification = Int(pair[1]).map { .emojiOnly(count: $0) } ?? .mixed
        #expect(classification == expected)
    }

    /// Truncation counts grapheme clusters and ends in an ellipsis within the limit.
    @Test func truncationKeepsWholeClustersWithinTheLimit() {
        // Arrange
        let text = "e\u{301}" + String(repeating: "\u{1F1E9}\u{1F1EA}", count: 5)

        // Act
        let results = [GraphemeTruncation.truncate(text, to: 6), GraphemeTruncation.truncate(text, to: 3), GraphemeTruncation.truncate(text, to: 0)]

        // Assert
        #expect(results == [text, "e\u{301}\u{1F1E9}\u{1F1EA}\u{2026}", ""])
    }

    /// Mention extraction lists users once in order and notes `@room`, wherever the pills sit.
    @Test func mentionExtractionListsUsersOnceAndNotesRoom() throws {
        // Arrange
        let document = RichContent.document(
            html: "<ul><li><a href=\"https://matrix.to/#/@b:x.org\">B</a></li></ul><blockquote>@room and <a href=\"https://matrix.to/#/@a:x.org\">A</a> <b><a href=\"https://matrix.to/#/@b:x.org\">B</a></b></blockquote>")

        // Act
        let mentions = MentionExtractor.mentions(in: document)

        // Assert
        #expect(mentions == DocumentMentions(users: [try UserId("@b:x.org"), try UserId("@a:x.org")], room: .present))
    }
}
