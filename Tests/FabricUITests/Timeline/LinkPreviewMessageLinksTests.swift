import FabricCore
import FabricMedia
import FabricRichText
import Testing

@testable import FabricUI

/// The links of a message as the preview policy reads them (ES 1.5.8): reading order, and links inside code or a
/// spoiler marked so that they are never previewed.
struct LinkPreviewMessageLinksTests {
    /// A plain body's links are prose in reading order, through quotes and lists; a link inside inline code or a
    /// spoiler is code, and a code block's text holds no link at all.
    @Test func linksInCodeAndSpoilersAreNeverProse() throws {
        // Arrange
        let link = { (url: String) throws -> RichInline in .link(try LinkURL(url), [.text(url)]) }
        let document = RichDocument(blocks: [
            .paragraph([.text("see "), try link("https://first.example/"), .text(" and "), .styled(.code, [try link("https://code.example/")])]),
            .quote([.paragraph([.spoiler(.unstated, [try link("https://hidden.example/")])])]),
            .codeBlock(.unspecified, UserText("https://block.example/")),
            .list(.bulleted, items: [[.paragraph([try link("https://listed.example/")])]]),
        ])

        // Act
        let links = MessageLinks.links(in: document)

        // Assert
        #expect(links == [
            MessageLink(text: "https://first.example/", placement: .prose),
            MessageLink(text: "https://code.example/", placement: .code),
            MessageLink(text: "https://hidden.example/", placement: .code),
            MessageLink(text: "https://listed.example/", placement: .prose),
        ])
    }

    /// A plain body's scanned links (the link scanner a plain body goes through) are prose.
    @Test func plainBodyLinksArePreviewed() {
        // Arrange
        let document = RichDocument(blocks: [.paragraph(LinkScanner.inlines(in: "look at https://example.com/page now"))])

        // Act
        let links = MessageLinks.links(in: document)

        // Assert
        #expect(links == [MessageLink(text: "https://example.com/page", placement: .prose)])
    }
}
