import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// Slack keeps lists and code inside a quote, numbers nested lists 1. / a. / i., and has a Divider button; the box is
/// driven with keys and its format actions, and what would be sent comes from the send path's own builder.
@MainActor
@Suite
struct ComposerQuotedBlocksTests {
    /// A bulleted list typed on a quote's lines stays inside the quote and is sent nested in it.
    @Test func bulletedListInsideAQuote() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type(">said\n- one\ntwo")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .quote([.paragraph([.text("said")]), .list(.bulleted, items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])]])]),
        ]))
        #expect(keyboard.sent.html == "<blockquote><p>said</p><ul><li>one</li><li>two</li></ul></blockquote>")
    }

    /// A numbered list typed on a quote's line stays inside the quote.
    @Test func numberedListInsideAQuote() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type(">1. one\ntwo")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .quote([.list(.numbered(start: .one), items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])]])]),
        ]))
        #expect(keyboard.sent.html == "<blockquote><ol><li>one</li><li>two</li></ol></blockquote>")
    }

    /// A fence typed on a quote's line opens code inside the quote.
    @Test func codeBlockInsideAQuote() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type(">said\n```let x = 1")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .quote([.paragraph([.text("said")]), .codeBlock(.unspecified, UserText("let x = 1"))]),
        ]))
        #expect(keyboard.sent.html == "<blockquote><p>said</p><pre><code>let x = 1</code></pre></blockquote>")
    }

    /// The new-line key on an empty item inside a quote leaves the list for the quote, not for plain text.
    @Test func leavingAQuotedListStaysInTheQuote() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type(">- one\n\nafter")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .quote([.list(.bulleted, items: [[.paragraph([.text("one")])]]), .paragraph([.text("after")])]),
        ]))
    }

    /// The Quote button puts a list into a quote and takes it out again, the list kept.
    @Test func quoteButtonWrapsAndUnwrapsAList() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("- one\ntwo")
        let list = RichBlock.list(.bulleted, items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])]])

        // Act
        keyboard.select(NSRange(location: 0, length: (keyboard.view.string as NSString).length))
        keyboard.view.toggleComposerQuote(nil)
        let quoted = keyboard.document
        let pressed = keyboard.view.formatsCoveringSelection()
        keyboard.view.toggleComposerQuote(nil)

        // Assert
        #expect(quoted == RichDocument(blocks: [.quote([list])]))
        #expect(pressed.isSuperset(of: [.quote, .bulletedList]))
        #expect(keyboard.document == RichDocument(blocks: [list]))
    }

    /// Quotes holding lists, nested lists and code are written into the box and read back unchanged.
    @Test func quotedBlocksRoundTrip() {
        // Arrange
        let document = RichDocument(blocks: [
            .paragraph([.text("before")]),
            .quote([
                .paragraph([.text("said")]),
                .list(.numbered(start: .one), items: [[.paragraph([.text("one")]), .list(.bulleted, items: [[.paragraph([.text("deep")])]])]]),
                .codeBlock(.unspecified, UserText("let x = 1\nlet y = 2")),
                .paragraph([.text("end")]),
            ]),
            .rule,
            .paragraph([.text("after")]),
        ])

        // Act
        let read = ComposerSerializer.document(from: ComposerSerializer.attributedString(from: document, typography: .standard))

        // Assert
        #expect(read == document)
    }

    /// Numbered items nested in each other count 1., then a., then i., as the message list and Slack number them.
    @Test func nestedNumbersCycleByDepth() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("1. one\n")
        keyboard.press(.tab)
        keyboard.type("two\n")
        keyboard.press(.tab)
        keyboard.type("three\n")
        keyboard.press(.tab)
        keyboard.type("four")

        // Assert
        #expect(keyboard.markers == ["1.", "a.", "i.", "1."])
    }

    /// The Divider button adds a rule after the caret's line and puts the caret on a plain line below it; it is sent as
    /// `<hr>`, and Backspace at the start of the line below takes it away.
    @Test func dividerIsSentAsARule() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type("above")
        keyboard.view.applyFormat(.divider, sender: nil)
        keyboard.type("below")
        let document = keyboard.document
        let html = keyboard.sent.html
        keyboard.caretToEnd()
        keyboard.select(NSRange(location: (keyboard.view.string as NSString).length - 5, length: 0))
        keyboard.press(.backspace)

        // Assert
        #expect(document == RichDocument(blocks: [.paragraph([.text("above")]), .rule, .paragraph([.text("below")])]))
        #expect(html == "<p>above</p><hr><p>below</p>")
        #expect(keyboard.document == RichDocument(blocks: [.paragraph([.text("above"), .lineBreak, .text("below")])]))
    }

    /// The Divider button on a quote's empty line splits the quote, and the line after it stays quoted, as in Slack's box.
    @Test func dividerInsideAQuoteKeepsTheNextLineQuoted() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type(">said\n")

        // Act
        keyboard.view.applyFormat(.divider, sender: nil)
        keyboard.type("after")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .quote([.paragraph([.text("said")])]), .rule, .quote([.paragraph([.text("after")])]),
        ]))
        #expect(keyboard.sent.html == "<blockquote>said</blockquote><hr><blockquote>after</blockquote>")
    }

    /// A fence typed on a list item inside a quote leaves the quote: the code block opens below it, as in Slack's box.
    @Test func fenceOnAQuotedItemLeavesTheQuote() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type(">said\n- one\n")

        // Act
        keyboard.type("```code")

        // Assert
        #expect(keyboard.document == RichDocument(blocks: [
            .quote([.paragraph([.text("said")]), .list(.bulleted, items: [[.paragraph([.text("one")])]])]),
            .codeBlock(.unspecified, UserText("code")),
        ]))
    }

    /// Text typed with the caret on a divider's line goes below the divider.
    @Test func typingOnADividerGoesBelowIt() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        keyboard.type("above")
        keyboard.view.applyFormat(.divider, sender: nil)

        // Act
        keyboard.press(.up)
        keyboard.type("x")

        // Assert
        #expect(keyboard.document.blocks.contains(.rule))
        #expect(keyboard.document.blocks.last == .paragraph([.text("x")]))
    }
}
