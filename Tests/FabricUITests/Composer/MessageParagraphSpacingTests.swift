import AppKit
import FabricCore
import FabricProtocol
import FabricRichText
import FabricUI
import Testing

/// The editor, the recipient and a second edit must agree on each authored blank line.
@MainActor
struct MessageParagraphSpacingTests {
    /// Numbered and bulleted items, headings, quotes, fenced code and styled prose on either side of a
    /// block boundary. The fallback includes the code fence lines; the editor draws them as formatting.
    static let blocks: [(String, String)] = [
        ("1. first\n2. second", "1. first\n2. second"),
        ("- first\n- second", "- first\n- second"),
        ("> first\n> second", "> first\n> second"),
        ("# Heading", "Heading"),
        ("```swift\nfirst\n\nsecond\n```", "```swift\nfirst\n\nsecond\n```"),
        ("**first** *second* ~~third~~ `fourth`", "first second third fourth"),
        ("[first](https://example.org/)", "first (https://example.org/)"),
    ]

    /// Checks tight joins, a usual paragraph break and deliberately repeated blank lines on both sides.
    @Test(arguments: 0...3, 0...3)
    func blockEdgesSurviveSendingDraftRestoreAndRepeatedEditing(before: Int, after: Int) {
        // Arrange
        for (source, fallback) in Self.blocks {
            let left = String(repeating: "\n", count: before + 1)
            let right = String(repeating: "\n", count: after + 1)
            let draft = MarkdownShortcuts.document(typing: "Intro" + left + source + right + "End", settings: .init(formatAsYouType: .enabled, headings: .enabled))
            let original = ComposerSerializer.attributedString(from: draft, typography: .standard)
            let expected = "Intro" + left + fallback + right + "End"

            // Act
            let restored = RichContent.document(html: HTMLSerializer.html(draft))
            let restoredText = ComposerSerializer.attributedString(from: restored, typography: .standard)
            let sent = OutgoingText(draft: ComposerSerializer.document(from: original), names: NoMentionNames())
            let displayed = RichContent.document(for: sent.messageContent(.text))
            let edit = MessageParagraphs.forEditing(displayed, body: UserText(sent.body))
            let editor = ComposerSerializer.attributedString(from: edit, typography: .standard)
            let resent = OutgoingText(draft: ComposerSerializer.document(from: editor), names: NoMentionNames())

            // Assert
            #expect(sent.body == expected, "\(source)")
            #expect(sent.format.formattedBody != nil)
            #expect(restoredText.string == original.string)
            #expect(editor.string == original.string)
            #expect(resent == sent)
        }
    }

    /// A literal Windows paste uses two UTF-16 units for one newline, even with an intentional blank line.
    @Test func pastedLineEndingsStaySingleInFormattedText() {
        // Arrange
        let first = RichDocument(blocks: [.paragraph([.styled(.bold, [.text("First")])])])
        let words = NSMutableAttributedString(attributedString: ComposerSerializer.attributedString(from: first, typography: .standard))
        words.append(NSAttributedString(string: "\r\n\r\nNext\u{2028}Last\u{2029}End"))

        // Act
        let draft = ComposerSerializer.document(from: words)
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Assert
        #expect(outgoing.body == "First\n\nNext\nLast\nEnd")
        #expect(outgoing.format.formattedBody != nil)
    }

    /// HTML pasted from another app keeps only the empty lines it spells out, without the break closing a block, and its
    /// web emoji pictures read as the emoji, as a paste lands in Slack.
    @Test func pastedHTMLAddsNoEmptyLinesAndReadsEmojiPictures() {
        // Arrange
        let html = #"<div><b>Title</b> <img alt=":clipboard:" src="https://example.org/1f4cb.png"><br></div><ul><li>one</li></ul>"#
            + #"<blockquote>said</blockquote><p><br></p><div>Done <img alt=":no_such_emoji:" src="https://example.org/x.png"></div>"#

        // Act
        let document = MessageParagraphs.forEditing(RichContent.document(html: EmojiTable.resolvingPictures(in: html)), body: nil, pasted: true)
        let text = PlainProjection.text(of: document, for: .outgoingBody, names: NoMentionNames()).revealForDisplay()

        // Assert
        #expect(text == "Title 📋\n- one\n> said\n\nDone :no_such_emoji:")
    }
}

