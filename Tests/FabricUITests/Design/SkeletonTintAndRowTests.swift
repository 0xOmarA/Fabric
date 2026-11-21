import AppKit
import FabricComponents
import FabricCore
import FabricUI
import Foundation
import SwiftUI
import Testing

/// C38's list and rail skeletons, the critic pass's tinted push buttons (5.4), C69's dependent checkbox and list card,
/// and the typography sheet's search field and monogram specimens, over the production view classes.
@MainActor
@Suite
struct SkeletonTintAndRowTests {
    /// C34's compact skeleton row (3.31.2): eight rows on the 28 pt pitch, each a 20 pt block at radius 5 centred in the
    /// glyph column (x 20, Slack's) and on the row, and one 8 pt bar at radius 4 from x 48, centred on the row, 42, 60,
    /// 45, 70 and 55 percent of the name column (the pane less 48 and the 16 pt trailing inset) in turn.
    @Test func listSkeletonIsEightCompactRowsOnTheRowPitch() {
        // Arrange
        let paneWidth: CGFloat = 260

        // Act
        let shapes = SkeletonView.listRows(paneWidth: paneWidth)
        let blocks = stride(from: 0, to: shapes.count, by: 2).map { shapes[$0] }
        let bars = stride(from: 1, to: shapes.count, by: 2).map { shapes[$0] }

        // Assert
        let name: CGFloat = 260 - 48 - 16
        #expect(shapes.count == 16)
        #expect(blocks.map(\.frame) == (0..<8).map { CGRect(x: 20, y: 4 + CGFloat($0) * 28, width: 20, height: 20) }, "\(blocks.map(\.frame))")
        #expect(blocks.allSatisfy { $0.radius == 5 })
        #expect(bars.map(\.frame.minX) == Array(repeating: 48, count: 8) && bars.map(\.frame.minY) == (0..<8).map { 10 + CGFloat($0) * 28 })
        #expect(bars.map(\.frame.height) == Array(repeating: 8, count: 8) && bars.allSatisfy { $0.radius == 4 })
        #expect(bars.map(\.frame.width) == [0.42, 0.60, 0.45, 0.70, 0.55, 0.42, 0.60, 0.45].map { ($0 * name).rounded() }, "\(bars.map(\.frame.width))")
    }

    /// The list skeleton follows the sidebar size as the rows do (C34's table): the large size gives 24 pt blocks at
    /// radius 6 on a 32 pt pitch, the small 18 pt blocks on 24.
    @Test func listSkeletonFollowsTheSidebarSize() {
        // Arrange
        let sizes: [ListSize] = [.small, .large]

        // Act
        let firstTwoBlocks = sizes.map { size in SkeletonView.listRows(paneWidth: 260, size: size, count: 2).filter { $0.frame.height != 8 } }

        // Assert
        #expect(firstTwoBlocks[0].map(\.frame) == [CGRect(x: 21, y: 3, width: 18, height: 18), CGRect(x: 21, y: 27, width: 18, height: 18)], "\(firstTwoBlocks[0].map(\.frame))")
        #expect(firstTwoBlocks[1].map(\.frame) == [CGRect(x: 18, y: 4, width: 24, height: 24), CGRect(x: 18, y: 36, width: 24, height: 24)], "\(firstTwoBlocks[1].map(\.frame))")
        #expect(firstTwoBlocks[1].allSatisfy { $0.radius == 6 })
    }

    /// 3.5.10 and 3.31.2: while the space hierarchy loads, the rail shows two skeleton space tiles as the single rail
    /// column draws its space tiles (D8): 32 pt on the 44 pt space pitch at radius 8, drawn with continuous corners, the
    /// same side, spacing and radius as the drawn tiles.
    @Test func railSkeletonIsTwoSpaceTilesAtTheTilesRadius() throws {
        // Arrange
        let shapes = SkeletonView.railTiles
        let drawnPitch = RailSpaceLayout.tileTop(at: 1) - RailSpaceLayout.tileTop(at: 0)
        let drawnRadius = RailTileButton.radius(of: .space(try RoomId("!space:example.org")))

        // Act
        let view = SkeletonView(shapes: shapes, surface: .field, label: "Loading", frame: CGRect(x: 0, y: 0, width: 32, height: 76))

        // Assert
        #expect(shapes.map(\.frame) == [CGRect(x: 0, y: 0, width: 32, height: 32), CGRect(x: 0, y: 44, width: 32, height: 32)])
        #expect(shapes.map(\.frame.width) == [FabricMetric[.railSpaceTile], FabricMetric[.railSpaceTile]])
        #expect(shapes[1].frame.minY - shapes[0].frame.minY == drawnPitch)
        #expect(view.shapeLayers.map(\.cornerRadius) == [drawnRadius, drawnRadius] && drawnRadius == 8)
        #expect(view.shapeLayers.allSatisfy { $0.cornerCurve == .continuous })
    }

    /// 5.4's critic pass: a tinted push button draws grey offscreen, so the critic pass paints its bezel in the bezel
    /// colour with the title in `onPrimary` over the plain pass, and leaves every pixel outside the bezel and the plain
    /// pass itself as they were.
    @Test func criticPassPaintsTheTintedBezelOverThePlainPass() throws {
        // Arrange
        let plain = try GalleryRenderer.blankBitmap(size: CGSize(width: 200, height: 60))
        let green = FabricColor.resolved(.primaryGreen, in: .light)
        let bezel = TintedBezel(
            frame: CGRect(x: 20, y: 16, width: 160, height: 28), colour: green, ink: FabricColor.resolved(.onPrimary, in: .light), title: "Show Storage",
            font: NSFont.systemFont(ofSize: 13))

        // Act
        let critic = try OffscreenTints.criticPass(of: plain, painting: [bezel])
        let grid = try PixelGrid(critic)
        let before = try PixelGrid(plain)

        // Assert
        let inside = grid.colour(atPoint: CGPoint(x: 30, y: 30))
        let ink = (0..<grid.width).contains { x in grid[x: x, y: 60].deltaE(to: SRGBValue(hex: 0xFFFFFF)) < 10 }
        #expect(inside.deltaE(to: green) < 2, "\(String(inside.hex, radix: 16))")
        #expect(grid.colour(atPoint: CGPoint(x: 30, y: 30)).alpha == 1 && grid.colour(atPoint: CGPoint(x: 10, y: 30)).alpha == 0)
        #expect(grid.colour(atPoint: CGPoint(x: 100, y: 8)).alpha == 0 && grid.colour(atPoint: CGPoint(x: 100, y: 52)).alpha == 0)
        #expect(ink, "the title draws in onPrimary on the bezel")
        #expect(before.colour(atPoint: CGPoint(x: 30, y: 30)).alpha == 0)
        #expect(critic.pixelsWide == plain.pixelsWide && critic.pixelsHigh == plain.pixelsHigh && critic.size == plain.size)
    }

    /// The critic pass finds the full page's tinted button: its visible bezel (the button less its alignment insets)
    /// in the page's coordinates, `primaryGreen` resolved in the page's appearance, and its title; untinted buttons are
    /// not painted.
    @Test(arguments: [DesignAppearance.light, .dark])
    func criticPassFindsTheFullPagesTintedButton(in appearance: DesignAppearance) throws {
        // Arrange
        let page = FullPageStateView.lockedAccount(server: "example.org", userID: "@noor:example.org", reason: nil, contactSupport: {}, appearance: appearance)
        page.appearance = appearance.appearance
        page.setFrameSize(NSSize(width: 560, height: 340))
        page.layoutSubtreeIfNeeded()

        // Act
        let bezels = OffscreenTints.bezels(in: page)
        let button = try #require(Self.descendants(of: page).compactMap { $0 as? TintedPushButton }.first)

        // Assert
        let bezel = try #require(bezels.first)
        let frame = button.convert(button.bounds, to: page)
        #expect(bezels.count == 1)
        #expect(bezel.title == button.title && bezel.colour == FabricColor.resolved(.primaryGreen, in: appearance))
        #expect(frame.contains(bezel.frame) && bezel.frame.height < frame.height + 0.01 && bezel.frame.height > frame.height * 0.6, "\(bezel.frame) in \(frame)")
    }

    /// C69: a dependent checkbox row is indented 24 pt under its parent (Slack's nested option, `preferences/045`) and,
    /// while the parent is off, cannot change and
    /// draws its title and help in the system's disabled ink; with the parent on, or at the top level, it is enabled
    /// in `bodyText` and `metaText`.
    @Test func dependentCheckboxIsIndentedAndDisabledWhileItsParentIsOff() {
        // Arrange
        let off = PrefsCheckboxRow("Include the sender's name", isOn: .constant(false), placement: .dependent(parent: .off))
        let on = PrefsCheckboxRow("Include the sender's name", isOn: .constant(true), placement: .dependent(parent: .on))
        let top = PrefsCheckboxRow("Show a preview of the message", isOn: .constant(true))

        // Act
        let indents = [off.indent, on.indent, top.indent]
        let allowed = [off.placementAllowsChanges, on.placementAllowsChanges, top.placementAllowsChanges]

        // Assert
        #expect(indents == [24, 24, 0])
        #expect(allowed == [false, true, true])
        #expect(PrefsCheckboxRow.titleColour(enabled: false) == .fixed(.disabledGlyph) && PrefsCheckboxRow.helpColour(enabled: false) == .fixed(.disabledGlyph))
        #expect(PrefsCheckboxRow.titleColour(enabled: true) == .fixed(.bodyText) && PrefsCheckboxRow.helpColour(enabled: true) == .fixed(.metaText))
    }

    /// C69's list card in the gallery: each row ends with the remove glyph in `metaText` inside its 24 pt target at the
    /// row's trailing end, and the add button sits under the card, 8 pt below it at the leading edge; the empty card
    /// draws neither.
    @Test func listCardDrawsRemoveButtonsAndTheAddButtonUnderIt() throws {
        // Arrange
        let sidecar = try GalleryRenderer.sidecar(of: .preferencesRows, appearance: .light)
        let cell = try #require(sidecar.cells.first { $0.state == "list-card" })
        let host = try #require(cell.views.first).frame
        let band = try #require(GalleryBand.regions(in: sidecar).firstIndex { $0.minY <= cell.frame.y && $0.maxY >= cell.frame.y + cell.frame.height })

        // Act
        let drawing = try GalleryRenderer.draw(.preferencesRows, appearance: .light, band: try #require(GalleryBand(index: band)))
        let grid = try PixelGrid(drawing.bitmap)
        let originY = drawing.region.minY
        let card = FabricColor.resolved(.cardBackground, in: .light)
        func differs(_ rect: CGRect, by limit: CGFloat) -> Bool {
            stride(from: rect.minY, to: rect.maxY, by: 0.5).contains { y in
                stride(from: rect.minX, to: rect.maxX, by: 0.5).contains { x in grid.colour(atPoint: CGPoint(x: x, y: y - originY)).deltaE(to: card) > limit }
            }
        }

        // Assert
        let cardLeft = host.x + 8, cardRight = host.x + host.width - 8, cardTop = host.y + 8
        let targets = (0..<2).map { row in CGRect(x: cardRight - 6 - 24, y: cardTop + CGFloat(row) * 37 + 6, width: 24, height: 24) }
        let gaps = (0..<2).map { row in CGRect(x: cardRight - 6 - 24 - 60, y: cardTop + CGFloat(row) * 37 + 6, width: 50, height: 24) }
        #expect(targets.allSatisfy { differs($0, by: 15) }, "remove glyphs at \(targets)")
        #expect(gaps.allSatisfy { !differs($0, by: 15) }, "nothing between the name and the remove glyph")
        let addTitle = CGRect(x: cardLeft, y: cardTop + 2 * 36 + 1 + 8 + 4, width: 120, height: 18)
        #expect(differs(addTitle, by: 40) && addTitle.maxY <= host.y + host.height, "the add button under the card at \(addTitle) in \(host)")
    }

    /// A font's weight trait.
    static func weight(of font: NSFont) -> CGFloat {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return traits?[.weight] as? CGFloat ?? 0
    }

    /// 2.2 and 2.6.4: the search field's specimen sits on the toolbar glass's stand-in (white 24 percent over the
    /// field, composited), its placeholder in `toolbarPlaceholder`'s stand-in and the typed query 13.5 Medium in `toolbarGlassInk`'s;
    /// C28's monogram initials are Semibold at 0.4 of a 36 pt tile for two and 0.5 of a 24 pt tile for one, in
    /// `monogramText` on a hue.
    @Test(arguments: [DesignAppearance.light, .dark])
    func searchFieldAndMonogramSpecimensSitOnTheirOwnSurfaces(in appearance: DesignAppearance) throws {
        // Arrange
        let cells = ComponentGallery.cells(of: .typography, appearance: appearance, options: .standard)

        // Act
        let search = try #require(cells.first { $0.state == "searchField" })
        let query = try #require(cells.first { $0.state == "searchField-query" })
        let two = try #require(cells.first { $0.state == "monogram-two-initials" })
        let one = try #require(cells.first { $0.state == "monogram-one-initial" })
        let labels = [two, one].compactMap { cell in Self.descendants(of: cell.view).compactMap { $0 as? NSTextField }.first }
        let fonts = labels.compactMap { SpecimenAndNoticeTests.font(of: $0.attributedStringValue) }
        let queryLabel = try #require(Self.descendants(of: query.view).compactMap { $0 as? NSTextField }.first)
        let queryFont = try #require(SpecimenAndNoticeTests.font(of: queryLabel.attributedStringValue))

        // Assert
        let glass = try #require(search.view.layer?.backgroundColor.flatMap(SpecimenAndNoticeTests.colour(cg:)))
        #expect(search.background == .field && query.background == .field)
        let expected = SRGBValue(red: 1, green: 1, blue: 1, alpha: 0.24).over(GalleryBackground.field.colour(in: appearance))
        #expect(glass.deltaE(to: expected) < 0.5 && glass.alpha == 1, "\(glass)")
        #expect(search.view.frame.height == 28 && search.view.layer?.cornerRadius == 14)
        #expect(queryFont.pointSize == 13.5 && Self.weight(of: queryFont) > 0.1 && Self.weight(of: queryFont) < 0.3, "\(queryFont)")
        #expect(fonts.count == 2 && abs(fonts[0].pointSize - 14.4) < 0.01 && abs(fonts[1].pointSize - 12) < 0.01, "\(fonts.map(\.pointSize))")
        #expect(fonts.allSatisfy { Self.weight(of: $0) >= 0.2 && Self.weight(of: $0) < 0.4 })
        #expect(two.view.frame.size == CGSize(width: 36, height: 36) && one.view.frame.size == CGSize(width: 24, height: 24))
    }

    /// Every view under `root`, `root` included.
    static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants)
    }
}
