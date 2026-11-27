import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricTextLayout

/// An excerpt from a line on (`LayoutRequest.excerptStart`): a search result folded around its match shows "…" in front
/// of the line it starts with, and the rest of its text as the message lays it out (LEAD-1).
struct ExcerptLayoutTests {
    /// The excerpt is "…" and the text from the cut on; the link after the cut stays a link over the same words, the
    /// pill before it is gone, and the text before the cut is not drawn. Fails if the cut moves any range wrongly.
    @Test func anExcerptStartsWithAnEllipsisAndKeepsItsLaterLinks() throws {
        // Arrange
        let names = TableMentionNames(users: ["@alice:example.org": "Alice Liddell"])
        var request = try LayoutFixtures.request(html: LayoutFixtures.typicalMessage, names: names)
        let whole = TextLayoutEngine.preparedText(for: request)
        let start = (whole.attributedString.string as NSString).range(of: "is green").location
        request.excerptStart = start

        // Act
        let excerpt = TextLayoutEngine.preparedText(for: request)

        // Assert
        let text = excerpt.attributedString.string
        #expect(text.hasPrefix("\u{2026}is green again"), "\(text)")
        #expect(!text.contains("Alice"))
        #expect(excerpt.interactiveRegions.count == 1)
        guard case .link(let link) = excerpt.interactiveRegions.first?.target else {
            Issue.record("the excerpt's regions: \(excerpt.interactiveRegions.map(\.target))")
            return
        }
        #expect(link.url.rawValue == "https://ci.example.org/runs/1234")
        #expect(excerpt.interactiveRegions.map { excerpt.text(in: $0.range) } == ["run 1234"])
    }

    /// No cut, or a cut at the text's start or past its end, lays out the whole text as it is.
    @Test(arguments: [nil, 0, 100_000] as [Int?])
    func noCutLaysOutTheWholeText(start: Int?) throws {
        // Arrange
        var request = try LayoutFixtures.request(plain: "The quarterly review covers every region.")
        request.excerptStart = start

        // Act
        let text = TextLayoutEngine.preparedText(for: request).attributedString.string

        // Assert
        #expect(text == "The quarterly review covers every region.")
    }
}
