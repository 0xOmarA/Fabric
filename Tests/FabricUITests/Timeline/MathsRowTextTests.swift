import FabricCore
import FabricRichText
import FabricSync
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The words a timeline row of a maths message reads (ES 1.7.2, 1.8.9): its one-line summary says the sender's HTML
/// fallback; VoiceOver reads what the row draws, the LaTeX source of a formula the typesetter sets (DESIGN [C41], owner
/// decision 16, answer 19) and the fallback of one it cannot set; the composer's visible text (the send-time check,
/// ES 1.7.6) keeps the source.
@MainActor
struct MathsRowTextTests {
    /// The specification's maths example as a received message.
    static let document = RichContent.document(
        html: #"This is an equation: <span data-mx-maths="\sin(x)=\frac{a}{b}">sin(<i>x</i>)=<sup><i>a</i></sup>/<sub><i>b</i></sub></span>"#)

    /// A message row from Alice showing `document`.
    static func row(_ document: RichDocument) throws -> TimelineItem {
        let event = try EventId("$maths:example.org")
        let header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let message = MessageItem(
            header: header, style: .text, document: document, mentions: DocumentMentions(users: [], room: .absent), reply: .none,
            mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(message))
    }

    /// The context of a live window in English.
    static let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))

    /// The summary of a maths message reads its fallback, never the LaTeX source; the row's VoiceOver label and the
    /// composer's visible text of the same document read the source.
    @Test func mathsMessageSummaryReadsTheFallbackWhileTheLabelAndComposerKeepTheSource() throws {
        // Arrange
        let item = try Self.row(Self.document)

        // Act
        let summary = TimelineText.summary(of: item.content, context: Self.context)
        let label = TimelineRowDescription(item: item, context: Self.context).label
        let composerText = VisibleText.of(Self.document)

        // Assert
        #expect(summary == "This is an equation: sin(x)=a/b")
        #expect(label.contains("This is an equation: \\sin(x)=\\frac{a}{b}"))
        #expect(composerText == "This is an equation: \\sin(x)=\\frac{a}{b}")
    }

    /// A maths message whose fallback is empty reads its source, so the row is never announced as blank.
    @Test func mathsMessageWithAnEmptyFallbackReadsItsSource() throws {
        // Arrange
        let item = try Self.row(RichContent.document(html: #"<div data-mx-maths="x^2"></div>"#))

        // Act
        let summary = TimelineText.summary(of: item.content, context: Self.context)
        let label = TimelineRowDescription(item: item, context: Self.context).label

        // Assert
        #expect(summary == "x^2")
        #expect(label.contains("x^2"))
    }

    /// A formula the typesetter cannot set is drawn as its fallback, and VoiceOver reads exactly that fallback, never
    /// the source after or instead of it: a block's three paragraphs, an inline span's words. With a fallback that
    /// shows nothing the row draws the source in monospace, and the label reads the source.
    ///
    /// Breakage (B22, 2026-11-15): the label read the raw source `\fabricnosuchcommand{a}` where the row drew "first",
    /// "second" and "third".
    @Test func formulaThatCannotBeSetReadsTheFallbackItDraws() throws {
        // Arrange
        let block = try Self.row(
            RichContent.document(html: #"<p>fallback</p><div data-mx-maths="\fabricnosuchcommand{a}"><p>first</p><p>second</p><p>third</p></div>"#))
        let inline = try Self.row(RichContent.document(html: #"Area <span data-mx-maths="\nosuch{r}">pi r squared</span> here"#))
        let empty = try Self.row(RichContent.document(html: #"<div data-mx-maths="\nosuch{q}"></div>"#))

        // Act
        let labels = [block, inline, empty].map { TimelineRowDescription(item: $0, context: Self.context).label }

        // Assert
        #expect(labels[0] == "Alice, 09:00, fallback\nfirst\nsecond\nthird")
        #expect(labels[1] == "Alice, 09:00, Area pi r squared here")
        #expect(labels[2] == "Alice, 09:00, \\nosuch{q}")
    }
}
