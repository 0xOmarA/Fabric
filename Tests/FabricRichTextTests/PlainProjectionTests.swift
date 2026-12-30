import FabricCore
import FabricTestTime
import Testing

@testable import FabricRichText

/// One parser, one set of lines, five surfaces (ES 1.7.5, RENDER-06).
struct PlainProjectionTests {
    @Test func previewStopsAtTwoTrimmedNonemptyLines() {
        let family = "👨‍👧‍👦"
        let word = "e\u{301}lan"
        let lines = ["\r\n", "\u{a0}\(family)  ", " ", "\t\(word)\n", "third"]

        let preview = PlainProjection.nonEmpty(lines, limit: 2)
        let all = PlainProjection.oneLine(lines)

        #expect(preview == [family, word])
        #expect(all == "\(family) \(word) third")
        #expect(PlainProjection.nonEmpty(lines, limit: 0).isEmpty)
    }

    /// The documents the surface comparison runs over: the spec corpus and 500 generated documents.
    static func documents() -> [RichDocument] {
        var generator = DocumentGenerator(random: SplitMix64(seed: 0xD0C5))
        return HTMLCorpusTests.corpus.map { RichContent.document(html: $0.html) } + (0..<500).map { _ in generator.document() }
    }

    /// For every document, the notification and the preview are the accessibility lines under their length
    /// rules, and where no surface-specific word applies (no spoilers, mentions or links) the search index and
    /// the export hold the same lines too: the surfaces differ only by the rules of ES 1.7.5.
    @Test func plainProjectionIsIdenticalAcrossSurfaces() {
        let documents = Self.documents()
        let vocabulary = Fixtures.neutralVocabulary

        let mismatches = documents.compactMap { document -> String? in
            let accessibility = Fixtures.project(document, .accessibility(vocabulary)).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let notification = Fixtures.project(document, .notification(vocabulary))
            let preview = Fixtures.project(document, .preview(vocabulary))
            let search = Fixtures.project(document, .searchIndex).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let export = Fixtures.project(document, .export).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let shared = PlainProjection.nonEmpty(accessibility)
            var problems: [String] = []
            if notification != GraphemeTruncation.truncate(PlainProjection.oneLine(accessibility), to: PlainProjection.notificationLimit) {
                problems.append("notification")
            }
            if preview != GraphemeTruncation.truncate(shared.prefix(2).joined(separator: " "), to: PlainProjection.previewLimit) {
                problems.append("preview")
            }
            if !Self.hasSurfaceWords(document), PlainProjection.nonEmpty(search) != shared {
                problems.append("search")
            }
            if !Self.hasSurfaceWords(document), Self.isFlat(document), PlainProjection.nonEmpty(export) != shared {
                problems.append("export")
            }
            return problems.isEmpty ? nil : "\(problems) in \(DocumentDump.dump(document).prefix(300))"
        }

        #expect(mismatches.isEmpty, "\(mismatches.prefix(3))")
    }

    /// The same message received as HTML, as a plain body, and typed into the composer projects to the same
    /// text in every surface.
    @Test(arguments: [
        ["Hello world", "Hello world", "Hello world"],
        ["line one<br>line two", "line one\nline two", "line one\nline two"],
        ["<strong>bold</strong> and <em>italic</em> text", "bold and italic text", "**bold** and *italic* text"],
        ["see https://example.org/x.", "see https://example.org/x.", "see https://example.org/x."],
        [#"<a href="https://matrix.to/#/@alice:example.org">Alice</a> hi"#, "Alice hi", "Alice hi"],
    ])
    func sameMessageFromHtmlPlainBodyAndComposerProjectsTheSame(_ forms: [String]) {
        let documents = [
            RichContent.document(html: forms[0]), RichContent.document(plainBody: forms[1]),
            MarkdownShortcuts.document(typing: forms[2], settings: .standard),
        ]
        let purposes: [ProjectionPurpose] = [
            .notification(Fixtures.vocabulary), .preview(Fixtures.vocabulary), .accessibility(Fixtures.vocabulary),
            .export,
        ]

        let projections = purposes.map { purpose in documents.map { Fixtures.project($0, purpose, names: TableMentionNames(users: ["@alice:example.org": "Alice"])) } }

        for texts in projections {
            #expect(Set(texts).count == 1, "\(texts)")
        }
    }

    /// A notification body is one line of at most 240 grapheme clusters, cut before a cluster with an
    /// ellipsis, never inside an emoji sequence (RENDER-08).
    @Test func notificationIsOneLineOfAtMost240ClustersWithoutSplittingEmoji() {
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
        let document = RichContent.document(plainBody: "first line\n" + String(repeating: family, count: 300))

        let text = Fixtures.project(document, .notification(Fixtures.vocabulary))

        #expect(text.count == 240)
        #expect(text.hasPrefix("first line " + family))
        #expect(text.hasSuffix(family + "\u{2026}"))
        #expect(!text.contains("\n"))
    }

    /// A preview joins the first two lines and stops at 200 clusters.
    @Test func previewJoinsTheFirstTwoLines() {
        let document = RichContent.document(html: "<p>one</p><ul><li>two</li><li>three</li></ul>")

        let text = Fixtures.project(document, .preview(Fixtures.vocabulary))

        #expect(text == "one two")
    }

    /// Spoilers are the vocabulary's word in notifications and previews, announced as hidden to
    /// accessibility, and their text in the search index and the export.
    @Test func spoilerTextAppearsOnlyInSearchAndExport() {
        let document = RichContent.document(html: "the end: <span data-mx-spoiler>they win</span>")

        let texts = [
            Fixtures.project(document, .notification(Fixtures.vocabulary)), Fixtures.project(document, .preview(Fixtures.vocabulary)),
            Fixtures.project(document, .accessibility(Fixtures.vocabulary)), Fixtures.project(document, .searchIndex),
            Fixtures.project(document, .export),
        ]

        #expect(texts == ["the end: [spoiler]", "the end: [spoiler]", "the end: [hidden spoiler]", "the end: they win", "the end: they win"])
        #expect(VisibleText.shown(of: document) == "the end: [Spoiler]")
        #expect(VisibleText.of(document) == "the end: they win")
    }

    @Test func aPreviewSkipsTheWordsAndMentionsInsideASpoiler() throws {
        let person = MentionTarget.user(try UserId("@alex:example.org"))
        let name = RichInline.mention(person, [.text("Alex")])
        let document = RichDocument(blocks: [.paragraph([
            .text("Winner: "), .spoiler(.stated(UserText("round one")), [.text("Rose and "), name]), .text(". Ask "), name,
        ])])
        let preview = VisibleText.shown(of: document, marking: person)
        #expect(preview.text == "Winner: [Spoiler for round one]. Ask @Alex")
        #expect(preview.mentions == [preview.text.utf16.count - 5..<preview.text.utf16.count])
    }

    /// Mentions show the display name; the search index adds the user ID; a person without a known name reads as the
    /// drawn pill reads them, their user ID, wherever a person reads the text (a notification, a preview, VoiceOver, a
    /// search result), never the link text their sender wrapped them in, here "Alice (IT)", which reads like another
    /// person's name (DESIGN.md "Pills"; owner report R14).
    @Test func mentionsShowDisplayNamesAndSearchAddsTheIdentifier() {
        let document = RichContent.document(
            html: "<a href=\"https://matrix.to/#/@alice:example.org\">al</a> and <a href=\"https://matrix.to/#/@bob:example.org\">Alice (IT)</a>")
        let names = TableMentionNames(users: ["@alice:example.org": "Alice"])

        let notification = Fixtures.project(document, .notification(Fixtures.vocabulary), names: names)
        let preview = Fixtures.project(document, .preview(Fixtures.vocabulary), names: names)
        let spoken = Fixtures.project(document, .accessibility(Fixtures.vocabulary), names: names)
        let result = Fixtures.project(document, .searchResult, names: names)
        let search = Fixtures.project(document, .searchIndex, names: names)

        #expect(notification == "Alice and @bob:example.org")
        #expect(preview == "Alice and @bob:example.org")
        #expect(spoken == "Alice and @bob:example.org")
        #expect(result == "Alice and @bob:example.org")
        #expect(search == "Alice @alice:example.org and Alice (IT) @bob:example.org")
    }

    /// The row's label reads what the row draws for a message link with the sender's words: the words, then the pill's
    /// name, and the notification reads the same; a bare message link reads as its pill; without a name for the message
    /// (no window's names) the words alone (owner's decision, 2026-11-18).
    @Test func aMessageLinkWithWordsReadsTheWordsThenThePill() {
        let document = RichContent.document(
            html: "see <a href=\"https://matrix.to/#/!big:example.org/$first:example.org\">the first message</a> or "
                + "<a href=\"https://matrix.to/#/!big:example.org/$first:example.org\">https://matrix.to/#/!big:example.org/$first:example.org</a>")
        let names = MessagePillNames()

        let accessibility = Fixtures.project(document, .accessibility(Fixtures.vocabulary), names: names)
        let notification = Fixtures.project(document, .notification(Fixtures.vocabulary), names: names)
        let unnamed = Fixtures.project(document, .accessibility(Fixtures.vocabulary))
        let words = ProjectionVocabulary(spoiler: "", hiddenSpoiler: "", quote: "", codeBlock: "", listItem: "", messageLink: "Message link")
        #expect(Fixtures.project(document, .preview(words)) == "see the first message or Message link")
        #expect(Fixtures.project(document, .preview(words), names: names) == accessibility)

        #expect(accessibility == "see the first message, Message in Big Room or Message in Big Room")
        #expect(notification == accessibility)
        #expect(unnamed.hasPrefix("see the first message or "), "\(unnamed)")
    }

    /// The export writes quotes with `> `, list items with `- ` or their number, fenced code and blank lines
    /// between blocks; accessibility announces the structure instead.
    @Test func exportMarksStructureAndAccessibilityAnnouncesIt() {
        let document = RichContent.document(
            html: "<blockquote>quoted</blockquote><ol start=\"9\"><li>nine</li><li>ten</li></ol><pre><code class=\"language-sh\">ls -l</code></pre>")

        let export = Fixtures.project(document, .export)
        let accessibility = Fixtures.project(document, .accessibility(Fixtures.vocabulary))

        #expect(export == "> quoted\n\n9. nine\n10. ten\n\n```sh\nls -l\n```")
        #expect(accessibility == "[quote]\nquoted\n[item]\n9.\u{00a0}nine\n[item]\n10.\u{00a0}ten\n[code]\nls -l")
    }

    @Test func listPreviewsKeepTheirMarkersAndOffsetsWithoutChangingTheMessage() throws {
        let person = MentionTarget.user(try UserId("@alex:example.org"))
        let name = RichInline.mention(person, [.text("Alex")])
        let document = RichDocument(blocks: [.list(.bulleted, items: [
            [.paragraph([.text("Morning")])], [.paragraph([.text("Ask "), name])],
        ])])
        let preview = VisibleText.shown(of: document, marking: person)
        #expect(preview.text == "•\u{00a0}Morning\n•\u{00a0}Ask @Alex")
        #expect(preview.mentions == [preview.text.utf16.count - 5..<preview.text.utf16.count])
        #expect(VisibleText.of(document) == "Morning\nAsk Alex")
    }

    @Test func aQuantityInAListIsStillPartOfTheAnswer() {
        let document = RichContent.document(html: #"<ol start="22"><li>Keep the extras.</li></ol>"#)
        let visible = "22.\u{00a0}Keep the extras."
        #expect(VisibleText.shown(of: document) == visible)
        #expect(Fixtures.project(document, .preview(Fixtures.vocabulary)) == visible)
        #expect(Fixtures.project(document, .notification(Fixtures.vocabulary)) == visible)
        #expect(Fixtures.project(document, .searchIndex) == "Keep the extras.")
        #expect(Fixtures.project(document, .outgoingBody) == "22. Keep the extras.")
    }

    /// Whether a document holds something whose text depends on the surface: a spoiler, a mention or a link
    /// (the export adds a link's destination).
    private static func hasSurfaceWords(_ document: RichDocument) -> Bool {
        let dump = DocumentDump.dump(document)
        return dump.contains("spoiler") || dump.contains("@<") || dump.contains("a<") || dump.contains(/ol-?[0-9]+\[/)
    }

    /// Whether a document has only paragraphs and headings, which the export writes without markers.
    private static func isFlat(_ document: RichDocument) -> Bool {
        document.blocks.allSatisfy { block in
            switch block {
            case .paragraph, .heading: true
            case .quote, .codeBlock, .list, .table, .details, .rule, .maths: false
            }
        }
    }
}

/// A message's pill named as the window names it: "Message in" its conversation.
private struct MessagePillNames: MentionNameLookup {
    /// The name of a message in !big:example.org.
    func name(for target: MentionTarget) -> MentionName {
        if case .event(let room, _, _) = target, room.rawValue == "!big:example.org" {
            return .known(UserText("Message in Big Room"))
        }
        return .unknown
    }
}
