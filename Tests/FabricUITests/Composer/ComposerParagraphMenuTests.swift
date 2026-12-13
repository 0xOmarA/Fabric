import AppKit
import FabricTestScratchTesting
import FabricComponents
import FabricRichText
import FabricUI
import Testing

/// The message box's Paragraph menu, as Slack's composer has it (the reference Slack, 2026-12-05): a 44 pt pilcrow and
/// chevron cell after Strikethrough whose menu gives the selected paragraphs a heading in one of three sizes, or makes
/// them plain.
@MainActor
struct ComposerParagraphMenuTests {
    /// The cell stands where Slack's button does: 128 pt after Bold's leading edge, 44 x 28 pt and level with Bold, with
    /// Add Link 185 pt after Bold and Quote 290; VoiceOver reaches it between Strikethrough and Add Link.
    @Test func paragraphCellStandsWhereSlacksDoes() throws {
        // Arrange
        let surface = ComposerSurfaceTests.surface(ComposerControllerFixture())
        let bar = surface.formattingRow

        // Act
        let paragraph = try #require(bar.paragraph)
        let bold = try checked(0, of: bar.cells, "Bold").frame
        let before = try checked(3, of: bar.cells, "preceding Paragraph")
        let after = try checked(4, of: bar.cells, "following Paragraph")
        let last = try checked(7, of: bar.cells, "last text style")
        let views = bar.subviews
        let order = [before, paragraph, after].compactMap { cell in views.firstIndex { $0 === cell } }

        // Assert
        #expect(paragraph.frame.minX - bold.minX == 128 && paragraph.frame.size == CGSize(width: 44, height: 28), "\(paragraph.frame)")
        #expect(paragraph.frame.midY == bold.midY && !paragraph.isHidden && bar.paragraphShown)
        #expect(after.frame.minX - bold.minX == 185 && last.frame.minX - bold.minX == 290)
        #expect(order.count == 3 && order == order.sorted(), "\(order)")
        #expect(paragraph.accessibilityLabel() == "Paragraph")
    }

    /// The menu lists Paragraph, Big heading, Medium heading and Small heading with their glyphs, Paragraph chosen for
    /// plain text; Big heading makes the paragraph an h1, which the menu then shows chosen and a send writes, and Paragraph
    /// makes it plain again.
    @Test func paragraphMenuGivesTheSelectionAHeading() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.type("Plans")
        let view = fixture.controller.textView
        let bar = surface.formattingRow

        // Act
        let plain = bar.paragraphMenu()
        plain.performActionForItem(at: 1)
        let heading = (style: view.paragraphStyleCoveringSelection(), menu: bar.paragraphMenu(), html: ComposerAddLinkTests.html(of: view))
        heading.menu.performActionForItem(at: 0)
        let back = (style: view.paragraphStyleCoveringSelection(), html: ComposerAddLinkTests.html(of: view))

        // Assert
        #expect(plain.items.map(\.title) == ["Paragraph", "Big heading", "Medium heading", "Small heading"])
        #expect(plain.items.allSatisfy { $0.identifier == MenuCard.option && $0.image?.size == CGSize(width: 20, height: 20) })
        #expect(plain.items.map(\.state) == [.on, .off, .off, .off])
        #expect(heading.style == .bigHeading && heading.html == "<h1>Plans</h1>", "\(heading.html)")
        #expect(heading.menu.items.map(\.state) == [.off, .on, .off, .off])
        #expect(back.style == .paragraph && back.html == "Plans", "\(back.html)")
    }

    /// Paragraph leaves a list item, quote or code line as it is, and a heading across two paragraphs reads as that
    /// heading only while both have it.
    @Test func paragraphOnlyUndoesHeadings() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        _ = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView
        fixture.type("one")
        view.applyFormat(.quote, sender: nil)

        // Act
        view.setParagraphStyle(.paragraph)
        let quoted = view.formatsCoveringSelection()
        view.setParagraphStyle(.smallHeading)
        let small = view.paragraphStyleCoveringSelection()
        fixture.type("\ntwo")
        view.setParagraphStyle(.mediumHeading)
        view.setSelectedRange(NSRange(location: 0, length: (view.string as NSString).length))
        let mixed = view.paragraphStyleCoveringSelection()

        // Assert
        #expect(quoted.contains(.quote))
        #expect(small == .smallHeading)
        #expect(mixed == .paragraph)
    }

    /// In a box too narrow for the cell, More's menu opens with Paragraph, the four styles its submenu.
    @Test func aParagraphCellThatDoesNotFitIsASubmenuOfMore() throws {
        // Arrange
        let surface = ComposerSurfaceTests.surface(ComposerControllerFixture(), width: 415)
        let bar = surface.formattingRow

        // Act
        let menu = bar.moreMenu()
        let first = try #require(menu.items.first)

        // Assert
        #expect(!bar.paragraphShown && bar.paragraph?.isHidden == true && bar.shownCount == 4)
        #expect(first.title == "Paragraph" && first.submenu?.items.map(\.title) == ["Paragraph", "Big heading", "Medium heading", "Small heading"])
        #expect(menu.items.dropFirst().map(\.title) == ComposerFormattingRow.items.dropFirst(4).map(\.label))
    }
}
