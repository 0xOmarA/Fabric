import FabricCore
import FabricJSON
import FabricProtocol
import Testing

@testable import FabricRichText

/// A spoiler's hidden text never reaches an outgoing `body` (`instant_messaging.md` 308 to 343; ES 1.7.5, 1.7.6; R110):
/// the body carries the spec's fallback, `[Spoiler]` or `[Spoiler for <reason>]`, block markers kept, while the formatted
/// body keeps the spoiler span; a draft that must go out as plain text says the fallback too. Copy (`.export`) and the
/// search index keep the text.
struct OutgoingSpoilerTests {
    /// The outgoing text of the HTML `html`.
    static func outgoing(_ html: String) -> OutgoingText {
        OutgoingText(draft: RichContent.document(html: html), names: NoMentionNames())
    }

    /// An unstated spoiler is `[Spoiler]` in the body, the hidden text only in the formatted body.
    @Test func spoilerBodyIsTheFallbackWithoutTheHiddenText() {
        // Arrange
        let html = "the end: <span data-mx-spoiler>they win</span>"

        // Act
        let outgoing = Self.outgoing(html)

        // Assert
        #expect(outgoing.body == "the end: [Spoiler]")
        #expect(!outgoing.body.contains("they win"))
        #expect(outgoing.format.formattedBody?.body.contains("<span data-mx-spoiler>they win</span>") == true)
    }

    /// A stated reason is part of the fallback.
    @Test func spoilerWithAReasonNamesItInTheFallback() {
        // Arrange
        let html = #"the end: <span data-mx-spoiler="plot">they win</span>"#

        // Act
        let outgoing = Self.outgoing(html)

        // Assert
        #expect(outgoing.body == "the end: [Spoiler for plot]")
    }

    /// A spoiler inside a quote and inside a list item keeps the block markers around its fallback.
    @Test func spoilerInAQuoteAndAListItemKeepsTheBlockMarkers() {
        // Arrange
        let quote = "<blockquote>the end: <span data-mx-spoiler>they win</span></blockquote>"
        let list = "<ul><li>the end: <span data-mx-spoiler>they win</span></li></ul>"

        // Act
        let quoted = Self.outgoing(quote)
        let listed = Self.outgoing(list)

        // Assert
        #expect(quoted.body == "> the end: [Spoiler]")
        #expect(listed.body == "- the end: [Spoiler]")
    }

    /// A draft whose HTML would change its visible text goes out as plain text, as C98 says, and its spoiler still says
    /// only the fallback there: the hidden text is in neither body.
    @Test func spoilerDraftFailingTheVisibleTextCheckNeverSendsTheHiddenText() {
        // Arrange
        let draft = RichDocument(blocks: [.paragraph([.styled(.bold, [.text("a\u{0C}b")]), .text(" "), .spoiler(.unstated, [.text("they win")])])])

        // Act
        let outgoing = OutgoingText(draft: draft, names: NoMentionNames())

        // Assert
        #expect(outgoing.format == .plain(.htmlWouldDiffer))
        #expect(outgoing.body == "a\u{0C}b [Spoiler]")
        #expect(!outgoing.body.contains("they win"))
    }

    /// The outgoing-body projection writes the fallback where export and the search index keep the text.
    @Test func outgoingBodyProjectionHidesWhatExportAndSearchKeep() {
        // Arrange
        let document = RichContent.document(html: "the end: <span data-mx-spoiler>they win</span>")

        // Act
        let body = PlainProjection.text(of: document, for: .outgoingBody, names: NoMentionNames()).revealForDisplay()
        let export = PlainProjection.text(of: document, for: .export, names: NoMentionNames()).revealForDisplay()
        let search = PlainProjection.text(of: document, for: .searchIndex, names: NoMentionNames()).revealForDisplay()

        // Assert
        #expect(body == "the end: [Spoiler]")
        #expect(export == "the end: they win")
        #expect(search == "the end: they win")
    }
}
