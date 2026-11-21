import AppKit
import FabricComponents
import Testing

/// The member count, request dot and selection use a stable native tab slot.
@MainActor
struct DetailsSectionTabGalleryTests {
    /// The request mark reserves ten points and re-layout must never repeat the member count.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func detailsTabsKeepOneCountAndDrawSelection(requests: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let tab = DetailsSectionTab(
            title: "Members", count: "4", upgrade: nil, requestsWait: requests, font: .systemFont(ofSize: 13),
            countFont: .systemFont(ofSize: 13)
        ) { _ in
            DetailsSectionTab.Palette(normal: .gray, active: .black, detail: .gray, badge: .systemBlue)
        }
        let nameAndCount = NSAttributedString(string: "Members 4", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let initialWidth = tab.fittingWidth
        let size = CGSize(width: initialWidth, height: 22)

        // Act
        let rest = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tab })
        let restInk = tab.drawnNameColour
        tab.isHovered = true
        let hover = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tab })
        let hoverInk = tab.drawnNameColour
        tab.isHovered = false
        tab.isSelected = true
        let selected = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in tab })

        // Assert
        #expect(initialWidth == nameAndCount.size().width.rounded(.up) + (requests ? 10 : 0))
        #expect(tab.fittingWidth == initialWidth && tab.attributedTitle.string == "Members 4")
        #expect(tab.state == .on && tab.drawnNameColour == .black)
        #expect(restInk == .gray && hoverInk == .black)
        let badge = tab.layer?.sublayers?.first { $0 is DotBadgeLayer }
        #expect(badge?.isHidden == !requests)
        #expect([rest, hover, selected].allSatisfy { $0.pixelsHigh == 44 })
    }
}
