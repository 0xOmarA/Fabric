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

    /// A details tab takes a click anywhere in its frame, which reaches down to the hairline: on its title, above it, and
    /// on the underline's place at its foot (B-118). Mistake: a borderless button's cell taking only its title's ink, so a
    /// click on the underline chose nothing.
    @Test func aTabTakesAClickAnywhereInItsFrame() throws {
        // Arrange
        let tab = DetailsSectionTab(
            title: "About", count: nil, upgrade: nil, requestsWait: false, font: .systemFont(ofSize: 13), countFont: .systemFont(ofSize: 13)
        ) { _ in
            DetailsSectionTab.Palette(normal: .gray, active: .black, detail: .gray, badge: .systemBlue)
        }
        let frame = CGRect(x: 20, y: 10, width: tab.fittingWidth, height: 32)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        tab.frame = frame
        window.contentView?.addSubview(tab)
        let cell = try #require(tab.cell)
        let heights: [CGFloat] = [1, 3, frame.height / 2, frame.height - 3]

        // Act
        let hits = try heights.map { height in
            let point = CGPoint(x: frame.midX, y: frame.minY + height)
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return cell.hitTest(for: event, in: tab.bounds, of: tab).contains(.contentArea)
        }
        withExtendedLifetime(window) {}

        // Assert
        #expect(hits == [true, true, true, true], "\(hits) at heights \(heights) of \(frame)")
    }
}
