import FabricCore
import FabricJSON
import FabricProtocol
import Testing

@testable import FabricRichText

/// Outgoing `body`, formatted body and `m.mentions` (ES 1.7.6, C98).
struct OutgoingTextTests {
    /// Plain Markdown from another client is reused only when it reconstructs the entire edited message.
    @Test func preservingMarkdownRequiresTheSameRichContent() {
        // Arrange
        let source = "**Route old** with [details](https://example.org/a)"
        let updated = source.replacing("old", with: "new")
        let settings = ShortcutSettings(formatAsYouType: .enabled, headings: .enabled)
        let draft = MarkdownShortcuts.document(typing: updated, settings: settings)
        let sent = OutgoingText(draft: draft, names: NoMentionNames())

        // Act
        let preserved = sent.preservingMarkdown(from: UserText(source), names: NoMentionNames())
        let unrelated = sent.preservingMarkdown(from: UserText(source.replacing("https://example.org/a", with: "https://example.org/b")), names: NoMentionNames())

        // Assert
        #expect(preserved.body == updated)
        #expect(preserved.format == sent.format)
        #expect(unrelated == sent)
    }

    /// The adversarial composer corpus of C98: text that template engines and Markdown converters have
    /// re-interpreted in other clients.
    static let adversarialCorpus = ["%(message)s", "[a]:[b]", "<client>", "$5 and $10", "$$x$$", String(repeating: "(", count: 100_000)]

    /// Typed into the composer, every adversarial text stays plain and is sent exactly as typed (the unit
    /// part of `adversarialComposerCorpusSendsVisibleText`; nio checks the wire in `ComposerInteropTests`).
    @Test(arguments: adversarialCorpus) func adversarialComposerTextIsSentExactlyAsTyped(_ typed: String) {
        // Arrange
        let draft = MarkdownShortcuts.document(typing: typed, settings: .standard)

        // Act
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Assert
        #expect(outgoing.body == typed)
        #expect(outgoing.format == .plain(.noFormatting))
        #expect(outgoing.mentions == MentionsContent())
    }

    /// Formatting typed as shortcuts is sent as HTML with a plain body of the visible text.
    @Test func shortcutFormattingIsSentAsHtmlWithTheVisibleTextAsBody() {
        // Arrange
        let draft = MarkdownShortcuts.document(typing: "**bold** and `code_x`", settings: .standard)

        // Act
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Assert
        #expect(outgoing.body == "bold and code_x")
        #expect(outgoing.format == .html(FormattedBody(format: .customHTML, body: "<strong>bold</strong> and <code>code_x</code>")))
    }

    /// A pill becomes a matrix.to link in the HTML, the display name in the body and the user in
    /// `m.mentions`; an `@room` pill sets `room`.
    @Test func pillsBecomeMatrixToLinksAndMentions() throws {
        // Arrange
        let alice = try UserId("@alice:example.org")
        let draft = RichDocument(blocks: [
            .paragraph([.mention(.user(alice), [.text("Alice")]), .text(" and "), .mention(.roomNotification, [.text("@room")])])
        ])

        // Act
        let outgoing = OutgoingText(draft: draft, names: TableMentionNames(users: ["@alice:example.org": "Alice"]))

        // Assert
        #expect(outgoing.body == "Alice and @room")
        #expect(outgoing.format == .html(FormattedBody(format: .customHTML, body: "<a href=\"https://matrix.to/#/@alice:example.org\">Alice</a> and @room")))
        #expect(outgoing.mentions == MentionsContent(userIds: [alice], room: true))
    }

    /// Quotes and lists give a body with `> ` and `- ` markers and HTML without wrapping paragraphs.
    @Test func blockFormattingGivesMarkedBodyAndMinimalHtml() {
        // Arrange
        let draft = MarkdownShortcuts.document(typing: "> wise words\n- one\n- two", settings: .standard)

        // Act
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Assert
        #expect(outgoing.body == "> wise words\n- one\n- two")
        #expect(outgoing.format == .html(FormattedBody(format: .customHTML, body: "<blockquote>wise words</blockquote><ul><li>one</li><li>two</li></ul>")))
    }

    /// When the HTML would not show the composer's text (a form feed collapses), the message is sent as plain text
    /// exactly as shown.
    @Test func htmlThatWouldChangeTheVisibleTextFallsBackToPlain() {
        // Arrange
        let draft = RichDocument(blocks: [.paragraph([.styled(.bold, [.text("a\u{0C}b")])])])

        // Act
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Assert
        #expect(outgoing.body == "a\u{0C}b")
        #expect(outgoing.format == .plain(.htmlWouldDiffer))
    }

    /// The message content carries msgtype, body, the formatted body and `m.mentions`, and nothing that would
    /// make a receiver read a reply fallback.
    @Test func messageContentCarriesBodyFormatAndMentions() throws {
        // Arrange
        let draft = MarkdownShortcuts.document(typing: "_hi_", settings: .standard)
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Act
        let json = String(decoding: try CanonicalJSON.encode(outgoing.messageContent(.emote).jsonValue()), as: UTF8.self)

        // Assert
        #expect(json == #"{"body":"hi","format":"org.matrix.custom.html","formatted_body":"<em>hi</em>","m.mentions":{},"msgtype":"m.emote"}"#)
    }
}
