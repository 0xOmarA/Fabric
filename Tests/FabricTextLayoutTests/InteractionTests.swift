import FabricCore
import FabricRichText
import Testing

@testable import FabricTextLayout

/// Regions, hit-testing, selection and copying: what the timeline's text view asks of a prepared text
/// (ES 1.7.4, 1.8.5).
struct InteractionTests {
    /// The typical message yields a pill region named from the member store and a link region whose target is the
    /// link's URL, in document order, each covering exactly its visible text.
    @Test func linksAndPillsBecomeRegionsWithTheirTargets() throws {
        // Arrange
        let names = TableMentionNames(users: ["@alice:example.org": "Alice Liddell"])
        let request = try LayoutFixtures.request(html: LayoutFixtures.typicalMessage, names: names)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let regions = prepared.interactiveRegions
        #expect(regions.count == 2)
        guard case .mention(.user(let user), nil) = regions.first?.target, case .link(let link) = regions.last?.target else {
            Issue.record("unexpected targets \(regions.map(\.target))")
            return
        }
        #expect(user.rawValue == "@alice:example.org")
        #expect(link.url.rawValue == "https://ci.example.org/runs/1234")
        #expect(regions.map { prepared.text(in: $0.range) } == ["Alice Liddell", "run 1234"])
        #expect(regions.allSatisfy { !$0.rects.isEmpty && $0.rects.allSatisfy { $0.width > 0 } })
    }

    /// A `matrix:` URI pill keeps the action it asks for where it applies, so activating it carries the intent (spec
    /// appendices, "Matrix URI scheme"), and drops one that does not apply; a matrix.to pill asks for nothing.
    @Test func matrixURIPillRegionsCarryTheirAction() throws {
        // Arrange
        let html = Self.actionPills

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        #expect(
            prepared.interactiveRegions.map(\.target) == [
                .mention(.user(try UserId("@alice:x.org")), action: .chat), .mention(.room(.alias(try RoomAlias("#plans:x.org")), via: []), action: .join),
                .mention(.user(try UserId("@bob:x.org")), action: nil), .mention(.user(try UserId("@carol:x.org")), action: nil),
            ])
    }

    /// Pills of `matrix:` URIs with an applicable action, an action that does not apply, and a matrix.to pill.
    private static let actionPills = #"<a href="matrix:u/alice:x.org?action=chat">chat</a> <a href="matrix:r/plans:x.org?action=join">join</a> "#
        + #"<a href="matrix:u/bob:x.org?action=join">Bob</a> <a href="https://matrix.to/#/@carol:x.org">Carol</a>"#

    /// A pill whose member is unknown shows its link text, and one with neither a name nor text shows the user ID.
    @Test func unknownPillFallsBackToLinkTextThenIdentifier() throws {
        // Arrange
        let html = "<a href=\"https://matrix.to/#/@bob:x.org\">Bobby</a> <a href=\"https://matrix.to/#/@carol:x.org\"></a>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        #expect(prepared.interactiveRegions.map { prepared.text(in: $0.range) } == ["Bobby", "@carol:x.org"])
    }

    /// The point at the middle of a region's rectangle finds that region; a point in plain text finds none.
    @Test func pointInsideALinkFindsItsRegion() throws {
        // Arrange
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: LayoutFixtures.typicalMessage))
        let link = try #require(prepared.interactiveRegions.last)
        let rect = try #require(link.rects.first)

        // Act
        let hit = prepared.region(at: LayoutPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2))
        let miss = prepared.region(at: LayoutPoint(x: 1, y: rect.y + rect.height / 2))

        // Assert
        #expect(hit == link)
        #expect(miss == nil)
    }

    /// Hit-testing maps the left of the first line to the start, a point far right of the last line to the end of
    /// the text, and a point in the middle of a word to a boundary inside that word.
    @Test func characterIndexFollowsThePointer() throws {
        // Arrange
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(plain: "hello world"))
        let world = try #require(prepared.selectionRects(for: prepared.snapped(6..<11)).first)

        // Act
        let start = prepared.characterIndex(at: LayoutPoint(x: -20, y: 2))
        let end = prepared.characterIndex(at: LayoutPoint(x: 5_000, y: 2))
        let inside = prepared.characterIndex(at: LayoutPoint(x: world.x + world.width / 2, y: world.y + 2))

        // Assert
        #expect(start.utf16Offset == 0)
        #expect(end.utf16Offset == 11)
        #expect((7...10).contains(inside.utf16Offset))
    }

    /// A selection across a wrapped line has one rectangle per line, and copying it gives the selected text with
    /// an inline image replaced by its alt text.
    @Test func selectionSpansLinesAndCopiesAltText() throws {
        // Arrange
        let html = "start <img src=\"mxc://x.org/e\" alt=\":party:\"> " + String(repeating: "filler words ", count: 20) + "end"
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, width: 200))

        // Act
        let rects = prepared.selectionRects(for: prepared.fullRange)
        let copied = prepared.text(in: prepared.fullRange)

        // Assert
        #expect(prepared.lines.count > 1)
        #expect(rects.count == prepared.lines.count)
        #expect(copied.hasPrefix("start :party: filler words"))
        #expect(copied.hasSuffix("end"))
        #expect(!copied.contains("\u{FFFC}"))
    }

    /// A spoiler is a region and a cover decoration over the same text, so revealing it changes no geometry.
    @Test func spoilerIsARegionWithACoverOverTheSameText() throws {
        // Arrange
        let html = "plot: <span data-mx-spoiler=\"ending\">the butler did it</span>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let region = try #require(prepared.interactiveRegions.first)
        let cover = try #require(prepared.decorations.first { $0.kind == .spoiler(SpoilerID(ordinal: 0)) })
        #expect(region.target == .spoiler(SpoilerID(ordinal: 0)))
        #expect(prepared.text(in: region.range) == "the butler did it")
        #expect(cover.rects == region.rects)
    }
}
