import FabricCore
import FabricProtocol
import Foundation
import Synchronization
import Testing

@testable import FabricRichText

/// The `@concurrent` entry points a main-actor caller awaits (BB 6.1, 6.2, ES 1.1): they give the documents and
/// text of the spec-derived goldens, and they run off the main thread.
struct ConcurrentEntryPointTests {
    /// Every corpus entry parsed through the `@concurrent` form, awaited from the main actor, matches its golden
    /// written from the spec's allowlist.
    @MainActor @Test(arguments: HTMLCorpusTests.corpus)
    func awaitedHtmlParseMatchesCorpusGolden(_ entry: HTMLCorpusTests.Case) async {
        // Arrange
        let html = entry.html

        // Act
        let document = await RichContent.parseDocument(html: html)

        // Assert
        #expect(DocumentDump.dump(document) == entry.golden)
    }

    /// The awaited message form strips a reply's fallback, prefers the formatted body and falls back to the
    /// body for an unknown format, as the synchronous pipeline does.
    @MainActor @Test func awaitedMessageParseStripsReplyFallbackAndHonoursFormat() async throws {
        // Arrange
        let relation = RelatesToContent(inReplyTo: InReplyTo(eventId: try EventId("$target")))
        let html = RoomMessageContent(
            body: "> <@a:x.org> q\n\nanswer",
            kind: .text(TextMessage(formatted: FormattedBody(format: .customHTML, body: "<mx-reply><blockquote>q</blockquote></mx-reply><b>answer</b>"))),
            relatesTo: relation)
        let plainReply = RoomMessageContent(body: "> quoted\n\nreply", kind: .text(TextMessage()), relatesTo: relation)
        let unknown = RoomMessageContent(
            body: "plain", kind: .notice(TextMessage(formatted: FormattedBody(format: .unknown("org.example.md"), body: "**md**"))))

        // Act
        let documents = [
            await RichContent.parseDocument(for: html),
            await RichContent.parseDocument(for: plainReply),
            await RichContent.parseDocument(for: unknown),
        ]

        // Assert
        #expect(documents.map(DocumentDump.dump) == [#"p(b("answer"))"#, #"p("reply")"#, #"p("plain")"#])
    }

    /// The awaited body form falls back to the body when the formatted body sanitises to nothing, and the
    /// awaited plain-body form keeps the line structure of ES 1.7.4.
    @MainActor @Test func awaitedBodyFormsFallBackAndKeepLineStructure() async {
        // Arrange
        let formatted = FormattedBody(format: .customHTML, body: "<script>x</script>")

        // Act
        let documents = [
            await RichContent.parseDocument(body: UserText("the body"), formatted: formatted, reply: .standalone),
            await RichContent.parseDocument(plainBody: "a\n\nb\nc"),
        ]

        // Assert
        #expect(documents.map(DocumentDump.dump) == [#"p("the body")"#, #"p("a") p("b" br "c")"#])
    }

    /// From the main actor, the synchronous projection consults the name lookup on the main thread while the
    /// awaited `@concurrent` projection consults it off the main thread, and both give the same text.
    @MainActor @Test func awaitedProjectionRunsOffTheMainThread() async {
        // Arrange
        let names = ThreadRecordingNames()
        let document = RichContent.document(html: #"<a href="https://matrix.to/#/@alice:example.org">al</a> hi"#)
        let purpose = ProjectionPurpose.preview(Fixtures.vocabulary)

        // Act
        let synchronous = PlainProjection.text(of: document, for: purpose, names: names)
        let awaited = await PlainProjection.projectText(of: document, for: purpose, names: names)

        // Assert
        #expect([synchronous.revealForDisplay(), awaited.revealForDisplay()] == ["Alice hi", "Alice hi"])
        #expect(names.recorded == [.main, .background])
    }
}

/// The thread a name lookup ran on.
enum LookupThread: Equatable, Sendable {
    /// The main thread, where the main actor runs.
    case main
    /// Any other thread, such as one of the global concurrent executor.
    case background
}

/// A name lookup that knows one name and records the thread of every lookup, so a test can see where a
/// projection ran.
final class ThreadRecordingNames: MentionNameLookup {
    /// The threads of the lookups so far, in order.
    private let threads = Mutex<[LookupThread]>([])

    /// The threads of the lookups so far, in order.
    var recorded: [LookupThread] {
        threads.withLock { $0 }
    }

    /// "Alice" for every target, after recording the current thread.
    func name(for target: MentionTarget) -> MentionName {
        threads.withLock { $0.append(Thread.isMainThread ? .main : .background) }
        return .known(UserText("Alice"))
    }
}
