import FabricCore
import Testing

@testable import FabricRichText

/// The totality of the rich-text pipeline over the seeded 10,000-input corpus of ES 1.7.9 (C97 part).
///
/// Every stage is a total function, so "never throws" is guaranteed by the types; what the corpus checks is
/// that every input finishes and leaves a document that keeps the sanitiser's promises: bounded depth, only
/// allowlisted links and `mxc` images, notification and preview text within their limits, and HTML that
/// parses back into the same document.
struct FuzzTests {
    /// The corpus size of ES 1.7.9.
    static let corpusSize = 10_000

    /// Every corpus input yields a document within the sanitiser's invariants, and its serialisation parses
    /// back into the same document whenever the HTML stays within the nesting limit.
    @Test func fuzzedHtmlNeverThrows() {
        // Arrange
        let inputs = FuzzCorpus.inputs(seed: 0xF022_2026, count: Self.corpusSize)
        let vocabulary = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden spoiler", quote: "quote", codeBlock: "code", listItem: "item")

        // Act
        let violations = inputs.enumerated().flatMap { index, input in
            Self.violations(of: input, vocabulary: vocabulary).map { "input \(index): \($0)" }
        }

        // Assert
        #expect(violations.isEmpty, "\(violations.count) violations, first: \(violations.prefix(5).joined(separator: "; "))")
    }

    /// The plain-body path is total too, and keeps every non-whitespace character of the body.
    @Test func fuzzedPlainBodiesKeepTheirText() {
        // Arrange
        let inputs = FuzzCorpus.inputs(seed: 0xB0D7_2026, count: 2_000)

        // Act
        let lost = inputs.filter { input in
            let visible = VisibleText.of(RichContent.document(plainBody: input))
            return visible.unicodeScalars.filter { !$0.properties.isWhitespace } != input.unicodeScalars.filter { !$0.properties.isWhitespace }
        }

        // Assert
        #expect(lost.isEmpty)
    }

    /// The broken invariants of one input.
    private static func violations(of input: String, vocabulary: ProjectionVocabulary) -> [String] {
        let document = RichContent.document(html: input)
        var found: [String] = []
        let depth = depth(of: document.blocks)
        if depth > TreeBuilder.maximumDepth + 1 {
            found.append("depth \(depth)")
        }
        for url in links(in: document.blocks) where (try? LinkURL(url.rawValue)) != url {
            found.append("link \(url.rawValue) does not revalidate")
        }
        let notification = PlainProjection.text(of: document, for: .notification(vocabulary), names: NoMentionNames()).revealForDisplay()
        if notification.count > PlainProjection.notificationLimit || notification.contains("\n") {
            found.append("notification of \(notification.count) clusters")
        }
        let preview = PlainProjection.text(of: document, for: .preview(vocabulary), names: NoMentionNames()).revealForDisplay()
        if preview.count > PlainProjection.previewLimit {
            found.append("preview of \(preview.count) clusters")
        }
        if case .emojiOnly(let count) = EmojiClassifier.classify(document), !(1...EmojiClassifier.maximumCount).contains(count) {
            found.append("emoji count \(count)")
        }
        let html = HTMLSerializer.html(document)
        if htmlDepth(html) <= TreeBuilder.maximumDepth {
            let reparsed = RichContent.document(html: html)
            let expected = DocumentDump.dump(document).replacing("|invalid>", with: "|->")
            if DocumentDump.dump(reparsed) != expected {
                found.append("round trip differs for \(DocumentDump.dump(document).prefix(200))")
            }
        }
        return found
    }

    /// The deepest nesting of blocks and inlines.
    private static func depth(of blocks: [RichBlock]) -> Int {
        blocks.map { block in
            switch block {
            case .paragraph(let content), .heading(_, let content): 1 + depth(of: content)
            case .quote(let inner), .maths(_, let inner): 1 + depth(of: inner)
            case .list(_, let items): 1 + (items.map { depth(of: $0) }.max() ?? 0)
            case .table(let table): 1 + ((table.header + table.body).flatMap(\.cells).map { depth(of: $0.content) }.max() ?? 0)
            case .details(let summary, let body): 1 + max(depth(of: summary), depth(of: body))
            case .codeBlock, .rule: 1
            }
        }.max() ?? 0
    }

    /// The deepest nesting of inlines.
    private static func depth(of inlines: [RichInline]) -> Int {
        inlines.map { inline in
            switch inline {
            case .styled(_, let children), .link(_, let children), .mention(_, let children, _), .colored(_, let children),
                .spoiler(_, let children), .maths(_, let children):
                1 + depth(of: children)
            case .text, .inlineImage, .lineBreak: 1
            }
        }.max() ?? 0
    }

    /// Every link destination in blocks.
    private static func links(in blocks: [RichBlock]) -> [LinkURL] {
        blocks.flatMap { block -> [LinkURL] in
            switch block {
            case .paragraph(let content), .heading(_, let content): links(in: content)
            case .quote(let inner), .maths(_, let inner): links(in: inner)
            case .list(_, let items): items.flatMap { links(in: $0) }
            case .table(let table): (table.header + table.body).flatMap(\.cells).flatMap { links(in: $0.content) }
            case .details(let summary, let body): links(in: summary) + links(in: body)
            case .codeBlock, .rule: []
            }
        }
    }

    /// Every link destination in inlines.
    private static func links(in inlines: [RichInline]) -> [LinkURL] {
        inlines.flatMap { inline -> [LinkURL] in
            switch inline {
            case .link(let target, let children): [target.url] + links(in: children)
            case .styled(_, let children), .mention(_, let children, _), .colored(_, let children), .spoiler(_, let children),
                .maths(_, let children):
                links(in: children)
            case .text, .inlineImage, .lineBreak: []
            }
        }
    }

    /// The deepest element nesting of HTML, by its tokens.
    private static func htmlDepth(_ html: String) -> Int {
        let voids: Set<String> = ["br", "hr", "img"]
        var depth = 0
        var deepest = 0
        for token in HTMLTokenizer(html) {
            switch token {
            case .startTag(let tag) where !voids.contains(tag.name):
                depth += 1
                deepest = max(deepest, depth)
            case .endTag(let name) where !voids.contains(name):
                depth -= 1
            case .startTag, .endTag, .text:
                break
            }
        }
        return deepest
    }
}
