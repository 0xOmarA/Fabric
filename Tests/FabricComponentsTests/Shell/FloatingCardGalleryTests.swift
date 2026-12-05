import AppKit
import FabricComponents
import Testing

/// The conversation, right card and search results use the same clipped shell surface.
@MainActor
struct FloatingCardGalleryTests {
    /// C30 preserves the leading divider and rounded trailing corners in each palette; a card another card follows can
    /// leave its trailing side open too, its top and bottom edges running on to meet the next card's.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func floatingAndAdjoiningCardsShareTheMeasuredSurface(appearance: ComponentGalleryAppearance, rightToLeft: Bool) throws {
        // Arrange
        let round = CornerRadii(uniform: 6)
        let trailing = CornerRadii(topLeading: 0, topTrailing: 6, bottomLeading: 0, bottomTrailing: 6)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .lightGray : .darkGray
        let fill: NSColor = dark ? .darkGray : .white

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 350, height: 104), appearance: appearance) { _ in
            let host = NSView()
            for (index, radii) in [round, trailing].enumerated() {
                let card = FloatingCardSurface(
                    frame: CGRect(x: 12 + CGFloat(index) * 166, y: 12, width: 150, height: 80), initialRadii: radii)
                card.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
                host.addSubview(card)
                card.applyPaint(FloatingCardPaint(
                    fill: fill.cgColor, radii: radii, edge: ink.cgColor,
                    edgeWidth: 1, openLeadingEdge: index == 1, seam: index == 1 ? ink.cgColor : nil,
                    highlight: nil, lineWidth: 1, shadows: []))
            }
            return host
        })
        try FrameGalleryPicture.write(bitmap, named: "shell-cards-\(appearance)-\(rightToLeft)")
        let path = FloatingCardSurface.path(
            in: CGRect(x: 0, y: 0, width: 150, height: 80), radii: trailing, flipped: true, leftToRight: !rightToLeft)
        let rect = CGRect(x: 0, y: 0, width: 150, height: 80)
        let openTrailing = FloatingCardSurface.path(in: rect, radii: trailing, flipped: true, leftToRight: !rightToLeft, openLeading: nil, openTrailing: 0.5)
        let openBoth = FloatingCardSurface.path(in: rect, radii: trailing, flipped: true, leftToRight: !rightToLeft, openLeading: 0.5, openTrailing: 0.5)

        // Assert
        #expect(path.contains(CGPoint(x: rightToLeft ? 149 : 1, y: 1)))
        #expect(!path.contains(CGPoint(x: rightToLeft ? 1 : 149, y: 1)))
        #expect(openTrailing.boundingBox == CGRect(x: rightToLeft ? -0.5 : 0, y: 0, width: 150.5, height: 80))
        #expect(openBoth.boundingBox == CGRect(x: -0.5, y: 0, width: 151, height: 80))
        #expect(bitmap.colorAt(x: 200, y: 110)?.alphaComponent == 1)
        #expect(bitmap.colorAt(x: 344, y: 110)?.alphaComponent == 0)
    }
}
