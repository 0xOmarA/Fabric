import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// Markdown as visible shortcuts in the composer (ES 1.7.7, I18N-06), checked against FabricRichText's shortcut
/// typist, which applies the same rules to a model of the composer.
@MainActor
@Suite
struct ComposerShortcutTests {
    /// Texts that exercise every block and inline shortcut and the places they must not apply.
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

    /// Typing each text into the composer gives the document the shortcut typist gives for it.
    @Test(arguments: corpus)
    func typingMatchesTheShortcutTypist(_ text: String) {
        // Arrange
        let harness = ComposerHarness()

        // Act
        harness.type(text)

        // Assert
        #expect(harness.view.document == MarkdownShortcuts.document(typing: text, settings: .standard))
    }

    /// The new-line key continues a quote, as Slack's box does, where the typist's Markdown starts a plain line after a
    /// quote line without a marker: the composer's line after it stays in the quote until the key is pressed on an empty
    /// line, which leaves the quote without adding a line.
    @Test func newLineKeyContinuesAQuoteUntilAnEmptyLine() {
        // Arrange
        let harness = ComposerHarness()

        // Act
        harness.type("> quoted line\nsecond\n\nafter")

        // Assert
        #expect(harness.view.document == RichDocument(blocks: [.quote([.paragraph([.text("quoted line"), .lineBreak, .text("second")])]), .paragraph([.text("after")])]))
    }

    /// One Undo after a shortcut applied restores the literal characters, and the shortcut's result is formatted.
    @Test func oneUndoRestoresTheLiteralCharacters() {
        // Arrange
        let harness = ComposerHarness()
        harness.type("say **hi**")
        let formatted = harness.view.document

        // Act
        harness.undo.undo()

        // Assert
        #expect(formatted == RichDocument(blocks: [.paragraph([.text("say "), .styled(.bold, [.text("hi")])])]))
        #expect(harness.text == "say **hi**")
    }

    /// With "Format as you type" off, every delimiter stays as typed.
    @Test func shortcutsOffKeepEveryCharacter() {
        // Arrange
        let harness = ComposerHarness(settings: .off)

        // Act
        harness.type("- **bold** _it_")

        // Assert
        #expect(harness.text == "- **bold** _it_")
        #expect(harness.view.document == RichDocument(blocks: [.paragraph([.text("- **bold** _it_")])]))
    }

    /// A shortcut applied right after a pill leaves the pill a mention and formats only the typed text.
    @Test func shortcutAfterAPillKeepsThePill() throws {
        // Arrange
        let harness = ComposerHarness()
        let alice = try UserId("@alice:example.org")
        harness.view.insertPill(.user(alice), displayText: "Alice", replacing: NSRange(location: 0, length: 0))

        // Act
        harness.type("*hi*")

        // Assert
        #expect(harness.view.document == RichDocument(blocks: [.paragraph([.mention(.user(alice), [.text("Alice")]), .text(" "), .styled(.italic, [.text("hi")])])]))
    }
}
