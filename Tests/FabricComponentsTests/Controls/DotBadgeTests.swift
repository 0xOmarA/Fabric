import AppKit
import FabricComponents
import Testing

/// Checks the C29 dot's outer measure, empty ring centre, and stronger contrast stroke.
@MainActor
struct DotBadgeTests {
    /// A ring keeps the same outer measure as its disc, with an empty centre and an uncut perimeter.
    @Test(arguments: ComponentGalleryAppearance.allCases, [6.0, 8.0, 10.0])
    func dotStylesShareTheMeasuredOuterBounds(appearance: ComponentGalleryAppearance, side: Double) throws {
        // Arrange
        let size = CGSize(width: side, height: side)
        let isIncreased = appearance.increasedContrast
        let disc = DotBadgeView(diameter: side, shape: .disc) { _ in .red }
        let width = DotBadgeShape.unreadRing(increasedContrast: isIncreased)
        let ring = DotBadgeView(diameter: side, shape: .ring(width: width)) { _ in .red }

        // Act
        let solid = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in disc })
        let hollow = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in ring })
        let outline = try #require(ring.layer?.sublayers?.first as? CAShapeLayer)
        let path = try #require(outline.path)

        // Assert
        #expect(disc.intrinsicContentSize == size && ring.intrinsicContentSize == size)
        #expect(solid.colorAt(x: solid.pixelsWide / 2, y: solid.pixelsHigh / 2)?.alphaComponent == 1)
        #expect(hollow.colorAt(x: hollow.pixelsWide / 2, y: hollow.pixelsHigh / 2)?.alphaComponent == 0)
        #expect((hollow.colorAt(x: 1, y: hollow.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.8)
        #expect(outline.lineWidth == (isIncreased ? 2 : 1.5))
        #expect(path.boundingBoxOfPath.insetBy(dx: -width / 2, dy: -width / 2) == CGRect(origin: .zero, size: size))
        #expect(!disc.isAccessibilityElement() && !ring.isAccessibilityElement())
    }

    /// A Settings badge can switch back to a numerical count without retaining the security disc.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsReusesTheDotLayerWithoutLeavingItOnAVisibleCount(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let badge = CountBadgeView(style: .hidden) { _ in CountBadgeColours(fill: .red, ink: .white) }
        let text = CountBadgeText("10", font: .systemFont(ofSize: 11))

        // Act
        badge.show(style: .settingsDot)
        let frame = badge.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: frame, appearance: appearance) { _ in badge })
        let mark = try #require(badge.layer?.sublayers?.first { $0 is DotBadgeLayer })
        let initiallyVisible = !mark.isHidden
        badge.show(style: .settingsCount, digits: text)
        let hiddenUnderCount = mark.isHidden
        badge.show(style: .settingsDot)

        // Assert
        #expect(frame == CGSize(width: 8, height: 8) && initiallyVisible)
        #expect(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent == 1)
        #expect(hiddenUnderCount && !mark.isHidden)
        #expect(badge.layer?.sublayers?.filter { $0 is DotBadgeLayer }.count == 1)
        #expect(!badge.subviews.contains { $0 is NSImageView })
    }
}
