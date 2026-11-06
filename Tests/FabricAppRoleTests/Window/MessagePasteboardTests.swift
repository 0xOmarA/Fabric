import FabricAppRole
import FabricCore
import FabricRichText
import FabricStore
import Testing

@testable import FabricPresentation

/// A timeline row's Copy as a pure rule (ES 1.8.5, `MessagePasteboard.text(of:)`): a message gives DC's plain projection
/// for export (pills by their text, links with their address), an own message still being sent its body, and a row
/// with no text nothing, so Copy leaves the pasteboard as it was. The pane putting the text on a pasteboard is
/// `TimelineActionsTests`' `copyPutsTheMessageTextOnThePasteboard`.
struct MessagePasteboardTests {
    /// A formatted body with a pill of Alice and a link to a plan.
    static let formattedBody = #"<a href="https://matrix.to/#/@alice:fabric.test">Alice</a> read <a href="https://example.org/plan">the plan</a>"#

    /// A plain message gives its body; a formatted one its pill by the pill's text and its link by its text followed by
    /// the address, the text the message's own selection copies as plain text.
    @Test func aMessageGivesItsTextWithPillsByTheirTextAndLinksWithTheirAddress() throws {
        // Arrange
        let plain = try TimelineRowFixtures.text("$plain:fabric.test", body: "message 0", own: false)
        let formatted = try TimelineRowFixtures.message(
            "$formatted:fabric.test",
            document: RichContent.document(html: Self.formattedBody), own: false)

        // Act
        let plainText = MessagePasteboard.text(of: plain)
        let formattedText = MessagePasteboard.text(of: formatted)

        // Assert
        #expect(plainText == "message 0")
        #expect(formattedText == "Alice read the plan (https://example.org/plan)")
    }

    /// An own message still being sent gives its body; an echo without a body (a reaction) gives nothing.
    @Test func anEchoGivesItsBodyAndAnEchoWithoutOneNothing() throws {
        // Arrange
        let message = try TimelineRowFixtures.outgoing("echo1", kind: .message, body: "on its way")
        let reaction = try TimelineRowFixtures.outgoing("echo2", kind: .reaction, body: nil)

        // Act
        let messageText = MessagePasteboard.text(of: message)
        let reactionText = MessagePasteboard.text(of: reaction)

        // Assert
        #expect(messageText == "on its way")
        #expect(reactionText == nil)
    }

    /// Rows without text (a redacted message, one still waiting for its keys, the read marker) give nothing, so Copy
    /// leaves the pasteboard as it was.
    @Test func rowsWithoutTextGiveNothing() throws {
        // Arrange
        let rows = [
            try TimelineRowFixtures.redacted("$gone:fabric.test", own: true),
            try TimelineRowFixtures.awaitingDecryption("$locked:fabric.test"),
            TimelineItem(id: .readMarker, content: .readMarker),
        ]

        // Act
        let texts = rows.map { MessagePasteboard.text(of: $0) }

        // Assert
        #expect(texts == [nil, nil, nil])
    }
}
