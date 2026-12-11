import AppKit
import FabricCore
import FabricProtocol
import FabricRichText
import FabricUI
import Testing

/// The owner's report of 2026-11-23: a quote he sent reached his colleague as plain text, and the `>` was gone when he
/// opened the message to edit it. Every way the message box offers to make a quote is driven here with key events, the
/// format bar's action, its shortcut and pastes; what would be sent comes from the send path's own builder, and the
/// sent message is put back into a box as a draft, a relaunch and an edit put it back.
@MainActor
@Suite
struct ComposerQuoteSendTests {
    /// One way of making a quote and what it must send.
    struct Way: Sendable, CustomTestStringConvertible {
        /// What the person does.
        let name: String
        /// The `body` that must leave.
        let body: String
        /// The `formatted_body` that must leave.
        let html: String
        /// Drives the box.
        let drive: @MainActor @Sendable (ComposerKeyboard) -> Void

        /// The way's name in test output.
        var testDescription: String {
            name
        }
    }

    /// The ways a quote is made with Slack's keys (`>` at a line's start quotes it at once, a newline is Shift-Return, the
    /// box's new-line key, and Backspace on an empty quoted line leaves the quote) and the format bar.
    nonisolated static let ways: [Way] = [
        Way(name: "> typed at the start of the first line", body: "> quoted", html: "<blockquote>quoted</blockquote>") {
            $0.type(">quoted")
        },
        Way(name: "a second marker on the same line stays literal", body: "> >quoted", html: "<blockquote>&gt;quoted</blockquote>") {
            $0.type(">>quoted")
        },
        Way(name: "a quote after a line of own text", body: "mine\n> quoted", html: "<p>mine</p><blockquote>quoted</blockquote>") {
            $0.type("mine\n>quoted")
        },
        Way(
            name: "own text after a quote", body: "> quoted\nmine", html: "<blockquote>quoted</blockquote><p>mine</p>"
        ) {
            $0.type(">quoted\n")
            $0.press(.backspace)
            $0.type("mine")
        },
        Way(name: "several quoted lines", body: "> one\n> two\n> three", html: "<blockquote>one<br>two<br>three</blockquote>") {
            $0.type(">one\ntwo\nthree")
        },
        Way(name: "an explicit blank line in the quote", body: "> one\n>\n> two", html: "<blockquote>one<br><br>two</blockquote>") {
            $0.type(">one\n>\n>two")
        },
        Way(name: "two explicit blank lines in the quote", body: "> one\n>\n>\n> two", html: "<blockquote>one<br><br><br>two</blockquote>") {
            $0.type(">one\n>\n>\ntwo")
        },
        Way(name: "a marker immediately after exiting joins the quote", body: "> one\n>\n> two", html: "<blockquote>one<br><br>two</blockquote>") {
            $0.type(">one\n\n>\n>two")
        },
        Way(name: "a quoted line followed by an empty line", body: "> quoted", html: "<blockquote>quoted</blockquote>") {
            $0.type(">quoted\n")
        },
        Way(
            name: "own text, an empty line, then a quote", body: "mine\n\n> quoted",
            html: "<p>mine</p><blockquote>quoted</blockquote>"
        ) { $0.type("mine\n\n>quoted") },
        Way(
            name: "own text, an empty line, a quote and an empty quoted line", body: "Hi,\n\n> quoted\nmine",
            html: "<p>Hi,</p><blockquote>quoted</blockquote><p>mine</p>"
        ) {
            $0.type("Hi,\n\n>quoted\n")
            $0.press(.backspace)
            $0.type("mine")
        },
        Way(name: "the format bar's quote button", body: "> quoted", html: "<blockquote>quoted</blockquote>") {
            $0.type("quoted")
            $0.view.toggleComposerQuote(nil)
        },
        Way(
            name: "the format bar's quote button after an empty line", body: "mine\n\n> quoted",
            html: "<p>mine</p><blockquote>quoted</blockquote>"
        ) {
            $0.type("mine\n\nquoted")
            $0.view.toggleComposerQuote(nil)
        },
        Way(name: "the quote shortcut", body: "> quoted", html: "<blockquote>quoted</blockquote>") {
            $0.type("quoted")
            $0.shortcut(for: .quote)
        },
        Way(
            name: "a quote with bold, inline code and a link, then a list", body: "> b and c_d https://example.org/a_b\n- item",
            html:
                "<blockquote><strong>b</strong> and <code>c_d</code> <a href=\"https://example.org/a_b\">https://example.org/a_b</a></blockquote><ul><li>item</li></ul>"
        ) {
            $0.type(">*b* and `c_d` https://example.org/a_b\n")
            $0.press(.backspace)
            $0.type("- item")
        },
        Way(
            name: "a quote with a mention", body: "> Alice said",
            html: "<blockquote><a href=\"https://matrix.to/#/@alice:example.org\">Alice</a> said</blockquote>"
        ) {
            $0.type(">")
            $0.view.insertPill(.user(ComposerFixture.alice), displayText: "Alice", replacing: NSRange(location: 0, length: 0))
            $0.caretToEnd()
            $0.type("said")
        },
        Way(
            name: "a quote, then a code block", body: "> quoted\n```\nlet x = 1\n```",
            html: "<blockquote>quoted</blockquote><pre><code>let x = 1</code></pre>"
        ) {
            $0.type(">quoted\n")
            $0.press(.backspace)
            $0.type("```let x = 1")
        },
        Way(name: "HTML pasted from another app", body: "mine\n\n> quoted", html: "<p>mine</p><blockquote>quoted</blockquote>") {
            $0.type("mine\n\n")
            $0.view.paste(.html("<blockquote>quoted</blockquote>"), changeCount: 0)
            if let html = $0.actions.htmlToParse.last {
                $0.view.insert(RichContent.document(html: html))
            }
        },
    ]

    /// Each way sends `<blockquote>` and a `body` whose quoted lines start with `> `.
    @Test(arguments: ways) func quoteIsSentAsAQuote(_ way: Way) {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        way.drive(keyboard)
        let sent = keyboard.sent

        // Assert
        #expect(sent.html == way.html)
        #expect(sent.body == way.body)
    }

    /// The sent message comes back whole wherever the box is filled again: as a draft kept in memory when the person
    /// switches conversations, as the stored draft a relaunch reads (its HTML), and as the message opened for editing (the
    /// event read back as the transcript reads it); in each the quote is drawn with its bar and sends the same message.
    @Test(arguments: ways) func quoteComesBackInDraftsAndEdits(_ way: Way) throws {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }
        way.drive(keyboard)
        let draft = keyboard.document
        let content = OutgoingText(draft: draft, names: NoMentionNames()).messageContent(.text)
        let fills: [RichDocument] = [
            ComposerSerializer.document(from: ComposerSerializer.attributedString(from: draft, typography: .standard)),
            RichContent.document(html: HTMLSerializer.html(draft)),
            MessageParagraphs.forEditing(RichContent.document(for: content), body: UserText(content.body)),
        ]

        // Act
        let refilled = fills.map { document -> (sent: (body: String, html: String?), bars: Int) in
            let box = ComposerKeyboard()
            defer { box.close() }
            box.view.setDocument(document)
            return (box.sent, box.marks.filter { $0.kind == .quoteBar }.count)
        }

        // Assert
        for (index, box) in refilled.enumerated() {
            #expect(box.sent.html == way.html, "fill \(index)")
            #expect(box.sent.body == way.body, "fill \(index)")
            #expect(box.bars > 0, "fill \(index) draws no quote bar")
        }
    }

    /// A table row pasted into a quote, then bold typed after it: the tab costs the message neither its quote nor its bold;
    /// the HTML and the body hold the tab (owner-1123-B).
    @Test func tableRowPastedIntoAQuoteKeepsItsFormatting() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.type(">")
        keyboard.view.paste(.plain("name\tvalue"), changeCount: 0)
        keyboard.type(" and *b*")
        let sent = keyboard.sent

        // Assert
        #expect(sent.html == "<blockquote>name\tvalue and <strong>b</strong></blockquote>")
        #expect(sent.body == "> name\tvalue and b")
    }

    /// Plain text pasted with a `>` becomes a quote with an empty line after it, as Slack lands pasted Markdown.
    @Test func pastedTextStartingWithAMarkerIsQuoted() {
        // Arrange
        let keyboard = ComposerKeyboard()
        defer { keyboard.close() }

        // Act
        keyboard.view.paste(.plain("> quoted\nmine"), changeCount: 0)
        let sent = keyboard.sent

        // Assert
        #expect(sent.body == "> quoted\n\nmine")
        #expect(sent.html?.hasPrefix("<blockquote>quoted</blockquote>") == true)
    }
}
