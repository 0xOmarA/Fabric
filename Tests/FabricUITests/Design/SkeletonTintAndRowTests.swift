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
