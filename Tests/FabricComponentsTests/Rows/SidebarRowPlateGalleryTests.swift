import AppKit
import FabricComponents
import Testing

/// Verifies the sidebar's shared native row paint in each display appearance.
@MainActor
struct SidebarRowPlateGalleryTests {
    /// Hover and selection must use the same measured plate. Headers and rows share the rows' inner focus ring; DM focus stays inside.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func hoverSelectionAndFocusFollowTheirMeasuredOutlines(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let home = PlateView(.compactConversation, size: CGSize(width: 260, height: 28))
        let dm = PlateView(.directMessage, size: CGSize(width: 260, height: 73))
        let firstSection = PlateView(.section(gap: 0), size: CGSize(width: 260, height: 24))
        let laterSection = PlateView(.section(gap: 10), size: CGSize(width: 260, height: 42))
        home.fill = nil
        dm.fill = .systemBlue
        firstSection.focused = false

        // Act
        let initialHome = try home.render(in: appearance)
        home.fill = .systemRed
        let homeHover = try home.render(in: appearance)
        home.fill = .systemBlue
        let homeSelection = try home.render(in: appearance)
        let directMessage = try dm.render(in: appearance)
        let firstHeader = try firstSection.render(in: appearance)
        let laterHeader = try laterSection.render(in: appearance)
        let focus = try Self.renderedInk(Self.focusInk, appearance: appearance)
        let separator = try Self.renderedInk(Self.separatorInk, appearance: appearance)
        try RowsGalleryArtifact.write(homeSelection, named: "home-row-selection", appearance: appearance)
        try RowsGalleryArtifact.write(directMessage, named: "dm-row-focus", appearance: appearance)
        try RowsGalleryArtifact.write(laterHeader, named: "section-row-focus", appearance: appearance)

        // Assert
        #expect(home.plate.fillRect == CGRect(x: 8, y: 0, width: 244, height: 28))
        #expect(home.plate.focusRect == CGRect(x: 11, y: 3, width: 238, height: 22))
        #expect(dm.plate.fillRect == CGRect(x: 0, y: 0, width: 260, height: 73))
        #expect(dm.plate.separatorRect == CGRect(x: 0, y: 72, width: 260, height: 1))
        #expect(firstSection.plate.fillRect == CGRect(x: 8, y: 0, width: 244, height: 24))
        #expect(laterSection.plate.focusRect == CGRect(x: 11, y: 13, width: 238, height: 26))
        #expect(Self.pixel(in: initialHome, x: 120, y: 14)?.alphaComponent == 0)
        #expect(Self.pixel(in: homeHover, x: 120, y: 14) != Self.pixel(in: homeSelection, x: 120, y: 14))
        #expect(Self.pixel(in: homeSelection, x: 4, y: 14)?.alphaComponent == 0)
        #expect(Self.pixel(in: homeSelection, x: 11, y: 14) == focus)
        #expect(Self.pixel(in: directMessage, x: 0, y: 36)?.alphaComponent == 1)
        #expect(Self.pixel(in: directMessage, x: 3, y: 36) == focus)
        #expect(Self.pixel(in: directMessage, x: 120, y: 72) == separator)
        #expect(Self.pixel(in: firstHeader, x: 7, y: 12)?.alphaComponent == 0)
        #expect(Self.pixel(in: laterHeader, x: 11, y: 26) == focus)
        #expect(Self.pixel(in: laterHeader, x: 120, y: 4)?.alphaComponent == 0)
    }

    /// Opaque focus ink permits an exact pixel comparison after rendering.
    private static let focusInk = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    /// Opaque separator ink distinct from both fill and focus.
    private static let separatorInk = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    /// Samples the first backing pixel at a point in the flipped fixture.
    private static func pixel(in bitmap: NSBitmapImageRep, x: Int, y: Int) -> NSColor? {
        bitmap.colorAt(x: x * 2, y: y * 2)?.usingColorSpace(.sRGB)
    }

    /// Samples an independent opaque swatch through the same offscreen colour conversion.
    private static func renderedInk(_ colour: NSColor, appearance: ComponentGalleryAppearance) throws -> NSColor {
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 4, height: 4), appearance: appearance) { _ in
            InkSwatch(colour: colour)
        })
        return try #require(pixel(in: bitmap, x: 2, y: 2))
    }

    /// The reference draws a flat colour without calling the row plate.
    private final class InkSwatch: NSView {
        /// The reference colour of a fully covered pixel.
        let colour: NSColor

        /// Uses the same native drawing context as the specimen.
        init(colour: NSColor) {
            self.colour = colour
            super.init(frame: .zero)
        }

        /// Swatches are built in code.
        required init?(coder: NSCoder) { nil }

        /// Fills the entire reference swatch.
        override func draw(_ dirtyRect: NSRect) {
            colour.setFill()
            bounds.fill()
        }
    }

    /// Uses the same drawing order as the native table's row callbacks.
    private final class PlateView: NSView {
        /// The exact body the screen mounts.
        let plate: SidebarRowPlate
        /// The hover or selected fill, when one is present.
        var fill: NSColor? = .systemRed
        /// Whether the table's keyboard focus outline is visible.
        var focused = true

        /// Supplies the token values used by the sidebar in the app.
        init(_ variant: SidebarRowPlate.Variant, size: CGSize) {
            let frame = CGRect(origin: .zero, size: size)
            let metrics = SidebarRowPlate.Metrics(compactInset: 8, compactRadius: 6, sectionRadius: 4, focusMargin: 2, focusWidth: 2)
            plate = SidebarRowPlate(variant, in: frame, metrics: metrics)
            super.init(frame: frame)
        }

        /// This offscreen fixture is constructed in code.
        required init?(coder: NSCoder) { nil }

        /// The sidebar table places subviews in top-down coordinates.
        override var isFlipped: Bool { true }

        /// Applies the shared painter under the current gallery appearance.
        func render(in appearance: ComponentGalleryAppearance) throws -> NSBitmapImageRep {
            try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in self })
        }

        /// Matches the production draw order.
        override func draw(_ dirtyRect: NSRect) {
            if let fill { plate.drawFill(fill) }
            plate.drawSeparator(SidebarRowPlateGalleryTests.separatorInk)
            if focused { plate.drawFocus(SidebarRowPlateGalleryTests.focusInk) }
        }
    }
}
