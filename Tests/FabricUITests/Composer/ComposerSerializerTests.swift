import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// The composer's text storage and `RichDocument` (ES 1.7.6, RENDER-04): what the composer writes back reads as the
/// same document, pills included.
@MainActor
@Suite
struct ComposerSerializerTests {
    /// Texts that exercise every block and inline shortcut of the Markdown typist and the places they must not apply.
    nonisolated static let corpus = [
        "plain words only",
        "**bold** and *italic* and _also_ and ~~gone~~ and `code`",
        "snake_case_name stays and https://x.org/a_b_c stays",
        "- one\n- two\n- three",
        "* star item\n1. numbered\n2. next",
        "> quoted line\n> second",
        "```swift\nlet x = 1\nlet y = 2\n```\nafter the code",
        "a [link](https://example.org) here",
        "word**not**bold and 2*3*4",
        "line one\n\nline three",
        "`a*b` then *c*",
    ]

    /// Every document the shortcut typist produces survives being written into the composer and read back.
    @Test(arguments: corpus)
    func composerDocumentsRoundTrip(_ text: String) {
        // Arrange
        let document = MarkdownShortcuts.document(typing: text, settings: .standard)

        // Act
        let written = ComposerSerializer.attributedString(from: document, typography: .standard)
        let read = ComposerSerializer.document(from: written)

        // Assert
        #expect(read == document)
    }

    /// A link whose text is its own address, as a rich paste brings one, is one chip character that reads back as the same
    /// link; a link with other text stays text.
    @Test func aLinkWhoseTextIsItsAddressIsOneChip() throws {
        // Arrange
        let chip = try LinkURL("https://example.com/docs/guide")
        let named = try LinkURL("https://example.com/notes")
        let document = RichDocument(blocks: [.paragraph([
            .text("See "), .link(named, [.text("the notes")]), .text(" then "), .link(chip, [.text("https://example.com/docs/guide")]),
        ])])

        // Act
        let written = ComposerSerializer.attributedString(from: document, typography: .standard)
        let read = ComposerSerializer.document(from: written)

        // Assert
        #expect(written.string == "See the notes then \u{FFFC}")
        #expect(read == document)
    }

    /// Pills of every kind read back as the same mentions, inside formatted text and lists.
    @Test func pillsRoundTripAsMentions() throws {
        // Arrange
        let room = try RoomAlias("#lounge:example.org")
        let event = try EventId("$abc")
        let server = try ServerName("example.org")
        let document = RichDocument(blocks: [
            .paragraph([
                .text("hi "), .mention(.user(ComposerFixture.alice), [.text("Alice")]), .text(" see "),
                .mention(.room(.alias(room), via: [server]), [.text("#lounge")]), .styled(.bold, [.text(" now")]),
            ]),
            .list(.bulleted, items: [[.paragraph([.mention(.event(.alias(room), event, via: []), [.text("that")])])], [.paragraph([.mention(.roomNotification, [.text("@room")])])]]),
        ])

        // Act
        let read = ComposerSerializer.document(from: ComposerSerializer.attributedString(from: document, typography: .standard))

        // Assert
        #expect(read == document)
    }

    /// Content the composer cannot edit comes in as its visible text, a rule as a divider, and empty lines at the ends are
    /// not sent.
    @Test func uneditableContentBecomesVisibleText() {
        // Arrange
        let document = RichDocument(blocks: [.paragraph([.colored(.foreground(RGBColor(red: 1, green: 2, blue: 3)), [.text("red")])]), .rule, .paragraph([.text("end")])])
        let padded = NSAttributedString(string: "\n\nmiddle\n\n")

        // Act
        let read = ComposerSerializer.document(from: ComposerSerializer.attributedString(from: document, typography: .standard))
        let trimmed = ComposerSerializer.document(from: padded)

        // Assert
        #expect(read == RichDocument(blocks: [.paragraph([.text("red")]), .rule, .paragraph([.text("end")])]))
        #expect(trimmed == RichDocument(blocks: [.paragraph([.text("middle")])]))
    }
}
