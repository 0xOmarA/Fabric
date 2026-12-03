import FabricCore
import FabricProtocol
import Testing

@testable import FabricRichText

/// Every construct the message box understands, typed (or, where typing cannot make it, built as the box builds it), sent
/// and read back (owner report 2026-11-23: a quote reached a colleague as plain text with its `>` gone, because a
/// block that ended in an empty line made the send fall back to plain text without the quote markers).
///
/// For each row: the `body` and `formatted_body` that leave, then the event read back as the transcript reads it, which
/// must hold the same structure (its HTML written again is the HTML sent) and give the same `body` again.
struct OutgoingRoundTripTests {
    /// The rows: what is typed, what is sent.
    static let rows: [SentRow] = [
        // Quotes, every shape the box can hold.
        SentRow("quote typed at the start", typed: "> quoted", body: "> quoted", html: "<blockquote>quoted</blockquote>"),
        SentRow("several quoted lines", typed: "> one\n> two", body: "> one\n> two", html: "<blockquote>one<br>two</blockquote>"),
        SentRow(
            "own text, then a quote", typed: "mine\n> quoted", body: "mine\n> quoted",
            html: "<p>mine</p><blockquote>quoted</blockquote>"),
        SentRow(
            "a quote, then own text", typed: "> quoted\nmine", body: "> quoted\nmine",
            html: "<blockquote>quoted</blockquote><p>mine</p>"),
        SentRow(
            "own text, an empty line, then a quote", typed: "mine\n\n> quoted", body: "mine\n\n> quoted",
            html: "<p>mine</p><blockquote>quoted</blockquote>"),
        SentRow(
            "a quote whose last line is empty",
            document: RichDocument(blocks: [.quote([.paragraph([.text("quoted"), .lineBreak])])]),
            body: "> quoted\n>", html: "<blockquote>quoted<br><br></blockquote>"),
        SentRow(
            "a quote with an empty line inside",
            document: RichDocument(blocks: [.quote([.paragraph([.text("one"), .lineBreak, .lineBreak, .text("two")])])]),
            body: "> one\n>\n> two", html: "<blockquote>one<br><br>two</blockquote>"),
        SentRow(
            "a quote whose last line is empty, then own text",
            document: RichDocument(blocks: [.quote([.paragraph([.text("quoted"), .lineBreak])]), .paragraph([.text("mine")])]),
            body: "> quoted\n>\nmine", html: "<blockquote>quoted<br><br></blockquote><p>mine</p>"),
        SentRow(
            "a quote, own text ending in an empty line, another quote", typed: "> one\nmine\n\n> two",
            body: "> one\nmine\n\n> two", html: "<blockquote>one</blockquote><p>mine</p><blockquote>two</blockquote>"),
        SentRow(
            "a quote with bold and inline code", typed: "> **b** and `c_d`", body: "> b and c_d",
            html: "<blockquote><strong>b</strong> and <code>c_d</code></blockquote>"),
        SentRow(
            "a quote with a link", typed: "> see https://example.org/a_b", body: "> see https://example.org/a_b",
            html: "<blockquote>see <a href=\"https://example.org/a_b\">https://example.org/a_b</a></blockquote>"),
        SentRow(
            "a quote with a mention",
            document: RichDocument(blocks: [.quote([.paragraph([.mention(.user(SentRow.alice), [.text("Alice")]), .text(" said")])])]),
            body: "> Alice said",
            html: "<blockquote><a href=\"https://matrix.to/#/@alice:example.org\">Alice</a> said</blockquote>"),
        SentRow(
            "a quote, then a list", typed: "> quoted\n- item", body: "> quoted\n- item",
            html: "<blockquote>quoted</blockquote><ul><li>item</li></ul>"),
        SentRow(
            "a quote, then a code block", typed: "> quoted\n```\nlet x = 1", body: "> quoted\n```\nlet x = 1\n```",
            html: "<blockquote>quoted</blockquote><pre><code>let x = 1</code></pre>"),
        SentRow(
            "a quote holding characters HTML escapes", typed: "> a < b & c > d", body: "> a < b & c > d",
            html: "<blockquote>a &lt; b &amp; c &gt; d</blockquote>"),
        // Tabs (pasted with a table row or a line of code): outside code HTML draws a tab as one space, so the message
        // keeps its formatting, the HTML holds the tab, the body keeps it, and the transcript reads one space, as for
        // the same message from another client; inside a code block the tab is kept everywhere.
        SentRow(
            "a quote holding a pasted tab", document: RichDocument(blocks: [.quote([.paragraph([.text("a\tb")])])]),
            body: "> a\tb", html: "<blockquote>a\tb</blockquote>", read: ("<blockquote>a b</blockquote>", "> a b")),
        SentRow(
            "a tab at the start of a quoted line",
            document: RichDocument(blocks: [.quote([.paragraph([.text("\tindented")])])]),
            body: "> \tindented", html: "<blockquote>&nbsp;indented</blockquote>",
            read: ("<blockquote>\u{00A0}indented</blockquote>", "> \u{00A0}indented")),
        SentRow(
            "a table row pasted into a quote, with bold",
            document: RichDocument(blocks: [.quote([.paragraph([.styled(.bold, [.text("name")]), .text("\tvalue\tmore")])])]),
            body: "> name\tvalue\tmore", html: "<blockquote><strong>name</strong>\tvalue\tmore</blockquote>",
            read: ("<blockquote><strong>name</strong> value more</blockquote>", "> name value more")),
        SentRow(
            "a list item holding a tab", document: RichDocument(blocks: [.list(.bulleted, items: [[.paragraph([.text("a\tb")])]])]),
            body: "- a\tb", html: "<ul><li>a\tb</li></ul>", read: ("<ul><li>a b</li></ul>", "- a b")),
        SentRow(
            "a space and a tab in bold", typed: "**a \tb**", body: "a \tb", html: "<strong>a &nbsp;b</strong>",
            read: ("<strong>a \u{00A0}b</strong>", "a \u{00A0}b")),
        SentRow(
            "inline code holding a tab", document: RichDocument(blocks: [.paragraph([.styled(.code, [.text("a\tb")])])]),
            body: "a\tb", html: "<code>a\tb</code>", read: ("<code>a b</code>", "a b")),
        SentRow(
            "a code block holding tabs", typed: "```\n\tindented\nx\ty", body: "```\n\tindented\nx\ty\n```",
            html: "<pre><code>\tindented\nx\ty</code></pre>"),
        SentRow("a tab in plain text", typed: "a\tb", body: "a\tb", html: nil),
        SentRow(
            "a quote typed inside a quote stays literal text in it", typed: "> > inner", body: "> > inner",
            html: "<blockquote>&gt; inner</blockquote>"),
        // A `>` that does not start a line is a character.
        SentRow("a > in the middle of a line", typed: "x > y", body: "x > y", html: nil),
        SentRow("an arrow", typed: "a -> b", body: "a -> b", html: nil),
        SentRow("a > with no space after it", typed: ">not a quote", body: ">not a quote", html: nil),
        // Everything else the box understands.
        SentRow("bulleted list", typed: "- one\n- two", body: "- one\n- two", html: "<ul><li>one</li><li>two</li></ul>"),
        SentRow("numbered list", typed: "1. one\n2. two", body: "1. one\n2. two", html: "<ol><li>one</li><li>two</li></ol>"),
        SentRow("numbered list from 3", typed: "3. three", body: "3. three", html: "<ol start=\"3\"><li>three</li></ol>"),
        SentRow(
            "own text, an empty line, then a list", typed: "mine\n\n- item", body: "mine\n\n- item",
            html: "<p>mine</p><ul><li>item</li></ul>"),
        SentRow(
            "heading", typed: "# Title\nmine", settings: SentRow.headings, body: "Title\nmine",
            html: "<h1>Title</h1><p>mine</p>"),
        SentRow("inline code", typed: "`code_x`", body: "code_x", html: "<code>code_x</code>"),
        SentRow(
            "code block", typed: "```\nlet x = 1\nlet y = 2", body: "```\nlet x = 1\nlet y = 2\n```",
            html: "<pre><code>let x = 1\nlet y = 2</code></pre>"),
        SentRow(
            "code block with a language", typed: "```swift\nlet x = 1", body: "```swift\nlet x = 1\n```",
            html: "<pre><code class=\"language-swift\">let x = 1</code></pre>"),
        SentRow(
            "own text, an empty line, then a code block", typed: "mine\n\n```\nx", body: "mine\n\n```\nx\n```",
            html: "<p>mine</p><pre><code>x</code></pre>"),
        SentRow("bold", typed: "**bold**", body: "bold", html: "<strong>bold</strong>"),
        SentRow("italic", typed: "*one* and _two_", body: "one and two", html: "<em>one</em> and <em>two</em>"),
        SentRow("strikethrough", typed: "~~gone~~", body: "gone", html: "<del>gone</del>"),
        SentRow(
            "link with text", typed: "[site](https://example.org/)", body: "site (https://example.org/)",
            html: "<a href=\"https://example.org/\">site</a>"),
        SentRow(
            "mention of a person and of a room",
            document: RichDocument(blocks: [
                .paragraph([
                    .mention(.user(SentRow.alice), [.text("Alice")]), .text(" in "),
                    .mention(.room(.alias(SentRow.lounge), via: []), [.text("#lounge:example.org")]),
                ])
            ]),
            body: "Alice in #lounge:example.org",
            html:
                "<a href=\"https://matrix.to/#/@alice:example.org\">Alice</a> in <a href=\"https://matrix.to/#/%23lounge:example.org\">#lounge:example.org</a>"
        ),
        SentRow("emoji", typed: "ok \u{1F604}", body: "ok \u{1F604}", html: nil),
        SentRow("line breaks", typed: "one\ntwo", body: "one\ntwo", html: nil),
        SentRow(
            "characters HTML escapes in formatted text", typed: "**a < b & c > d**", body: "a < b & c > d",
            html: "<strong>a &lt; b &amp; c &gt; d</strong>"),
    ]

    /// Each row leaves with its `body` and `formatted_body`, and the transcript reads it back to the same structure and
    /// the same `body`.
    @Test(arguments: rows) func sentTextReadsBackAsTyped(_ row: SentRow) {
        // Arrange
        let draft = row.draft

        // Act
        let content = OutgoingText(draft: draft, names: NoMentionNames()).messageContent(.text)
        let transcript = RichContent.document(for: content)

        // Assert
        let formatted: FormattedBody? = if case .text(let message) = content.kind { message.formatted } else { nil }
        #expect(content.body == row.body, "body of \(row.name)")
        #expect(formatted?.body == row.html, "formatted_body of \(row.name)")
        #expect(formatted.map { _ in HTMLSerializer.html(transcript) } == row.readHTML, "transcript structure of \(row.name)")
        #expect(
            PlainProjection.text(of: MessageParagraphs.forEditing(transcript, body: UserText(content.body)), for: .outgoingBody, names: NoMentionNames()).revealForDisplay()
                == (row.html == nil ? VisibleText.of(transcript) : row.readBody), "transcript of \(row.name) reads as sent")
    }
}

/// One row of `OutgoingRoundTripTests`.
struct SentRow: Sendable, CustomTestStringConvertible {
    /// A user to mention.
    static let alice = try! UserId("@alice:example.org")
    /// A room alias to mention.
    static let lounge = try! RoomAlias("#lounge:example.org")
    /// Shortcuts with headings on.
    static let headings = ShortcutSettings(formatAsYouType: .enabled, headings: .enabled)

    /// What the row checks.
    let name: String
    /// The message box's document.
    let draft: RichDocument
    /// The `body` sent.
    let body: String
    /// The `formatted_body` sent, nil for plain text.
    let html: String?
    /// The HTML of the transcript's reading of the event: `html`, except where HTML draws a tab as a space.
    let readHTML: String?
    /// The body the transcript's reading projects to: `body`, except where HTML draws a tab as a space.
    let readBody: String

    /// A row whose document is what typing `typed` into the box makes; `read` is what the transcript reads back when it
    /// differs from what was sent (a tab drawn as a space).
    init(
        _ name: String, typed: String, settings: ShortcutSettings = .standard, body: String, html: String?,
        read: (html: String, body: String)? = nil
    ) {
        self.name = name
        draft = MarkdownShortcuts.document(typing: typed, settings: settings)
        self.body = body
        self.html = html
        readHTML = read?.html ?? html
        readBody = read?.body ?? body
    }

    /// A row whose document the box makes with keys typing cannot express in one string (an empty last quoted line, a
    /// pasted tab, a pill).
    init(_ name: String, document: RichDocument, body: String, html: String?, read: (html: String, body: String)? = nil) {
        self.name = name
        draft = document
        self.body = body
        self.html = html
        readHTML = read?.html ?? html
        readBody = read?.body ?? body
    }

    /// The row's name in test output.
    var testDescription: String {
        name
    }
}
