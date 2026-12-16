import FabricCore
import FabricProtocol
import FabricTestTime
import Testing

@testable import FabricRichText

/// The lossless HTML round trip of Fabric's subset, so editing never loses formatting (ES 1.7.6, RENDER-04).
///
/// Weaker oracle (ES 4.2): the property is Fabric's serialiser against Fabric's parser; the parser itself is
/// pinned by the spec-derived corpus of `HTMLCorpusTests`.
struct RoundTripTests {
    /// The number of random documents.
    static let documentCount = 2_000
    /// The shards the documents run in, each a case of its own, so every case stays well under a second.
    static let documentShards = 16

    /// For every one of 2,000 random canonical documents (the shard's slice of them, each generated from the corpus
    /// seed and its own index), parsing the serialised HTML gives back the same document.
    @Test(arguments: 0..<RoundTripTests.documentShards) func documentToHtmlToDocumentIsTheIdentity(shard: Int) {
        // Arrange
        let indices = FuzzCorpus.slice(shard, of: Self.documentShards, size: Self.documentCount)
        let documents = indices.map { index in
            var generator = DocumentGenerator(random: SplitMix64(seed: 0x5EED_0004, item: index))
            return generator.document()
        }

        // Act
        let mismatches = documents.compactMap { document -> String? in
            let html = HTMLSerializer.html(document)
            let reparsed = RichContent.document(html: html)
            return reparsed == document ? nil : "\(DocumentDump.dump(document))\n  html: \(html)\n  got:  \(DocumentDump.dump(reparsed))"
        }

        // Assert
        #expect(documents.count == indices.count)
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

    /// The content URI of the emote tests.
    static let catURI = "mxc://example.org/cat"
    /// A received emote that declares both sides.
    static let receivedEmote = #"<img data-mx-emoticon src="mxc://example.org/cat" alt="cat" width="64" height="48">"#
    /// The HTML of the composed pair of emotes.
    static let composedEmotes =
        #"<img data-mx-emoticon src="mxc://example.org/cat" alt="a waving cat" title="cat_wave" height="32"> <img data-mx-emoticon src="mxc://example.org/cat" alt="cat_sit" title="cat_sit" height="32">"#
    /// The HTML of the received emote written again.
    static let rewrittenEmote = #"<img data-mx-emoticon src="mxc://example.org/cat" alt="cat" height="32">"#
    /// The HTML of a picture with its declared size.
    static let pictureHTML = #"<img src="mxc://example.org/cat" alt="photo" width="64" height="48">"#

    /// A custom emote is written with `data-mx-emoticon`, its alt text, its shortcode as `title` and a height of 32
    /// and no width, whatever size it declared; the composer's emote of a pack image takes the image's body as alt
    /// text, or the shortcode when the body is absent or empty; a picture keeps its declared size and no emote marks
    /// (`image_packs.md`). A received emote that declared a size parses back from its rewritten HTML into the same
    /// document, since an emote carries no declared size.
    @Test func customEmotesAreWrittenWithEmoticonTitleAndHeight32() throws {
        // Arrange
        let source = try MxcUri(Self.catURI)
        let described = ImagePackImage(shortcode: "cat_wave", url: source, body: "a waving cat")
        let undescribed = ImagePackImage(shortcode: "cat_sit", url: source, body: "")
        let received = RichContent.document(html: Self.receivedEmote)
        let picture = RichDocument(blocks: [.paragraph([.inlineImage(source, alt: UserText("photo"), kind: .picture(.valid(try PixelSize(width: 64, height: 48))))])])

        // Act
        let composed = HTMLSerializer.html(RichDocument(blocks: [.paragraph([.customEmote(described), .text(" "), .customEmote(undescribed)])]))
        let rewritten = HTMLSerializer.html(received)
        let written = HTMLSerializer.html(picture)
        let reparsed = RichContent.document(html: rewritten)

        // Assert
        #expect(composed == Self.composedEmotes)
        #expect(rewritten == Self.rewrittenEmote)
        #expect(written == Self.pictureHTML)
        #expect(reparsed == received)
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
