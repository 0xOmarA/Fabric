import Testing

@testable import FabricRichText

/// The lossless HTML round trip of Fabric's subset, so editing never loses formatting (ES 1.7.6, RENDER-04).
///
/// Weaker oracle (ES 4.2): the property is Fabric's serialiser against Fabric's parser; the parser itself is
/// pinned by the spec-derived corpus of `HTMLCorpusTests`.
struct RoundTripTests {
    /// For 2,000 random canonical documents, parsing the serialised HTML gives back the same document.
    @Test func documentToHtmlToDocumentIsTheIdentity() {
        // Arrange
        var generator = DocumentGenerator(random: SeededGenerator(seed: 0x5EED_0004))
        let documents = (0..<2_000).map { _ in generator.document() }

        // Act
        let mismatches = documents.compactMap { document -> String? in
            let html = HTMLSerializer.html(document)
            let reparsed = RichContent.document(html: html)
            return reparsed == document ? nil : "\(DocumentDump.dump(document))\n  html: \(html)\n  got:  \(DocumentDump.dump(reparsed))"
        }

        // Assert
        #expect(mismatches.isEmpty, "\(mismatches.prefix(3).joined(separator: "\n"))")
    }

    /// Every document of the HTML corpus serialises to HTML that parses back into the same document, so a
    /// received message edited in Fabric keeps its formatting. The one loss is an image size declared
    /// invalid, which has no valid value to write and comes back absent.
    @Test(arguments: HTMLCorpusTests.corpus) func parsedCorpusDocumentSerialisesBackToItself(_ entry: HTMLCorpusTests.Case) {
        // Arrange
        let document = RichContent.document(html: entry.html)

        // Act
        let reparsed = RichContent.document(html: HTMLSerializer.html(document))

        // Assert
        #expect(DocumentDump.dump(reparsed) == DocumentDump.dump(document).replacing("|invalid>", with: "|->"))
    }

    /// A single paragraph is written without a wrapping `p`, line breaks as `br` and pills as matrix.to links
    /// (ES 1.7.6).
    @Test func singleParagraphHasNoWrappingParagraphAndPillsAreMatrixToLinks() {
        // Arrange
        let document = RichDocument(blocks: [
            .paragraph([
                .text("Hi "), .mention(.user(DocumentGenerator.user), [.text("Alice")]), .lineBreak,
                .styled(.bold, [.text("a < b")]),
            ])
        ])

        // Act
        let html = HTMLSerializer.html(document)

        // Assert
        #expect(html == "Hi <a href=\"https://matrix.to/#/@alice:example.org\">Alice</a><br><strong>a &lt; b</strong>")
    }

    /// Spaces HTML would collapse are written as no-break spaces, so the message shows them everywhere.
    @Test func collapsibleSpacesAreWrittenAsNoBreakSpaces() {
        // Arrange
        let document = RichDocument(blocks: [.paragraph([.text(" two  spaces "), .styled(.bold, [.text("x")])])])

        // Act
        let html = HTMLSerializer.html(document)

        // Assert
        #expect(html == "&nbsp;two &nbsp;spaces <strong>x</strong>")
    }
}
