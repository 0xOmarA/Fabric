import FabricCore
import FabricProtocol
import Testing

@testable import FabricRichText

/// Plain bodies and reply fallbacks: one newline semantics and one strip step (ES 1.7.1, 1.7.4, RENDER-05,
/// RENDER-12).
///
/// Weaker oracle (ES 4.2): line-structure goldens written from ES 1.7.4 and the fallback rules of
/// `rich_replies.md`.
struct PlainBodyTests {
    /// Line structure goldens: a newline is a line break, blank lines separate paragraphs, nothing else is
    /// interpreted and spaces are kept (RENDER-12).
    @Test(arguments: [
        ["", ""],
        [" \t ", ""],
        ["  café 👨‍👧‍👦 ", #"p("  café 👨‍👧‍👦 ")"#],
        ["a\nb", #"p("a" br "b")"#],
        ["a\n\nb", #"p("a") p("b")"#],
        ["a\n\n\n\nb", #"p("a") p() p() p("b")"#],
        ["\n\na\n\n", #"p("a")"#],
        ["  two  spaces", #"p("  two  spaces")"#],
        ["a\r\nb\rc", #"p("a" br "b" br "c")"#],
        ["a\n \t \nb", #"p("a") p("b")"#],
        ["**not bold** # not a heading\n> not a quote", #"p("**not bold** # not a heading" br "> not a quote")"#],
    ])
    func plainBodyLineStructureMatchesGolden(_ pair: [String]) {
        // Arrange
        let body = pair[0]

        // Act
        let document = RichContent.document(plainBody: body)

        // Assert
        #expect(DocumentDump.dump(document) == pair[1])
    }

    /// A reply's leading `> ` lines and the blank line after them are removed, once.
    @Test(arguments: [
        ["> <@alice:example.org> original\n> second line\n\nmy reply", "my reply"],
        ["> quoted\nreply directly after", "reply directly after"],
        ["> only a fallback", ""],
        [">no space is kept\nreply", ">no space is kept\nreply"],
        ["reply\n> later quote", "reply\n> later quote"],
    ])
    func replyFallbackLinesAreStrippedFromTheBody(_ pair: [String]) {
        // Arrange
        let body = pair[0]

        // Act
        let stripped = ReplyFallback.strip(body: body)

        // Assert
        #expect(stripped == pair[1])
    }

    /// A message that replies to nothing keeps its leading quote: only replies lose a fallback.
    @Test func standaloneMessageKeepsItsLeadingQuote() throws {
        // Arrange
        let reply = RoomMessageContent(
            body: "> quoted\n\nreply", kind: .text(TextMessage()),
            relatesTo: RelatesToContent(inReplyTo: InReplyTo(eventId: try EventId("$target"))))
        let standalone = RoomMessageContent(body: "> quoted\n\nreply", kind: .text(TextMessage()))

        // Act
        let documents = [RichContent.document(for: reply), RichContent.document(for: standalone)]

        // Assert
        #expect(documents.map(DocumentDump.dump) == [#"p("reply")"#, #"p("> quoted") p("reply")"#])
    }

    /// A reply's formatted body loses its `mx-reply` and is preferred over the body; an unknown format falls
    /// back to the body.
    @Test func formattedReplyLosesMxReplyAndUnknownFormatsUseTheBody() throws {
        // Arrange
        let relation = RelatesToContent(inReplyTo: InReplyTo(eventId: try EventId("$target")))
        let html = RoomMessageContent(
            body: "> <@a:x.org> q\n\nanswer",
            kind: .text(TextMessage(formatted: FormattedBody(format: .customHTML, body: "<mx-reply><blockquote>q</blockquote></mx-reply><b>answer</b>"))),
            relatesTo: relation)
        let unknown = RoomMessageContent(
            body: "plain", kind: .notice(TextMessage(formatted: FormattedBody(format: .unknown("org.example.md"), body: "**md**"))))

        // Act
        let documents = [RichContent.document(for: html), RichContent.document(for: unknown)]

        // Assert
        #expect(documents.map(DocumentDump.dump) == [#"p(b("answer"))"#, #"p("plain")"#])
    }
}
