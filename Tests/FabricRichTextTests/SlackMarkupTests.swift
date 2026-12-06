import FabricCore
import Testing

@testable import FabricRichText

/// Slack's markup applied at send to text that reached the box whole.
struct SlackMarkupTests {
    /// Emoji names the tests know.
    static func emoji(_ name: String) -> String? {
        ["clipboard": "📋", "wave": "👋", "+1": "👍"][name]
    }

    /// One paragraph of `text`, its newlines line breaks.
    static func pasted(_ text: String) -> RichDocument {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? [] : [RichInline.text(UserText(String($0)))] }
        return RichDocument(blocks: [.paragraph(Array(lines.joined(separator: [.lineBreak])))])
    }

    /// Converts `text` pasted as one paragraph.
    static func convert(_ text: String) -> RichDocument {
        SlackMarkup.converted(pasted(text), emoji: emoji)
    }

    /// `*x*` is bold, `_x_` italic, `~x~` struck through and `` `x` `` code, as in Slack.
    @Test(arguments: [
        ("*x*", InlineStyle.bold), ("_x_", .italic), ("~x~", .strikethrough), ("`x`", .code),
    ])
    func eachMarkGivesItsStyle(_ text: String, _ style: InlineStyle) {
        #expect(Self.convert("say \(text) now") == RichDocument(blocks: [.paragraph([.text("say "), .styled(style, [.text("x")]), .text(" now")])]))
    }

    /// Marks nest, and markup inside code stays as typed.
    @Test func marksNestButCodeKeepsItsCharacters() {
        #expect(Self.convert("*_both_* `*not*`") == RichDocument(blocks: [.paragraph([
            .styled(.bold, [.styled(.italic, [.text("both")])]), .text(" "), .styled(.code, [.text("*not*")]),
        ])]))
    }

    /// A known `:name:` becomes its emoji; an unknown one, and a time, stay as typed.
    @Test func knownNamesBecomeEmoji() {
        #expect(Self.convert("copy :clipboard: :+1: :nope: at 12:30:") == Self.pasted("copy 📋 👍 :nope: at 12:30:"))
    }

    /// Lines starting with `>` are a quote, one space after the marker dropped; the lines after them are a paragraph.
    @Test func leadingMarkerLinesAreAQuote() {
        #expect(Self.convert("> said *this*\n>and that\nmine") == RichDocument(blocks: [
            .quote([.paragraph([.text("said "), .styled(.bold, [.text("this")]), .lineBreak, .text("and that")])]),
            .paragraph([.text("mine")]),
        ]))
    }

    /// Fences make a code block, on their own lines or around one line, and the code keeps its markup.
    @Test func fencesMakeACodeBlock() {
        #expect(Self.convert("before\n```\nlet *x* = 1\n```\nafter") == RichDocument(blocks: [
            .paragraph([.text("before")]), .codeBlock(.unspecified, UserText("let *x* = 1")), .paragraph([.text("after")]),
        ]))
        #expect(Self.convert("```one line```") == RichDocument(blocks: [.codeBlock(.unspecified, UserText("one line"))]))
    }

    /// An unclosed fence stays as typed.
    @Test func unclosedFenceStaysText() {
        #expect(Self.convert("```\nnot code") == Self.pasted("```\nnot code"))
    }

    /// Delimiters inside words, around spaces, in sums and in web addresses stay as typed.
    @Test func delimitersThatAreNotMarkupStay() {
        for text in ["snake_case_name", "2*3*4", "* not bold *", "https://x.org/a_b_c_ and more", "**"] {
            #expect(Self.convert(text) == Self.pasted(text), "\(text)")
        }
    }

    /// Text formatted while typed, and text in a list, keeps its formatting; markup left in a list item is applied.
    @Test func formattedTextAndListsKeepTheirShape() {
        let typed = RichDocument(blocks: [
            .paragraph([.styled(.bold, [.text("done")])]),
            .list(.bulleted, items: [[.paragraph([.text("an _item_")])]]),
        ])
        #expect(SlackMarkup.converted(typed, emoji: Self.emoji) == RichDocument(blocks: [
            .paragraph([.styled(.bold, [.text("done")])]),
            .list(.bulleted, items: [[.paragraph([.text("an "), .styled(.italic, [.text("item")])])]]),
        ]))
    }
}
