import AppKit
import FabricComponents
import Testing

/// The open conversation row's solid action strip in both display appearances.
@MainActor
struct RowSwipeActionsGalleryTests {
    /// Buttons use separate full-height backgrounds and a shared boundary, each as wide as the widest, with their actions;
    /// Leave, which others see, takes no first click from another app.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func swipeCommandsAreSolidFromEdgeToEdge(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        var invoked: [String] = []
        let strip = RowSwipeActionsView(actions: [
            .init(title: "Hide Alerts", image: NSImage(systemSymbolName: "bell.slash.fill", accessibilityDescription: nil), fill: .systemIndigo, ink: .white) {
                invoked.append("alerts")
            },
            .init(title: "Leave", image: nil, fill: .systemRed, ink: .white, reachesOthers: true) { invoked.append("leave") },
        ], font: CenteredTextProbe.lato(12, .bold))
        let size = CGSize(width: strip.measuredWidth, height: 28)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in strip })
        let alerts = try #require(strip.buttons.first)
        let leave = try #require(strip.buttons.last)
        alerts.performClick(nil)
        leave.performClick(nil)
        let firstInk = bitmap.colorAt(x: 1, y: 1)
        let lastInk = bitmap.colorAt(x: bitmap.pixelsWide - 2, y: bitmap.pixelsHigh - 2)

        // Assert
        #expect(alerts.frame.height == size.height && leave.frame.height == size.height)
        #expect(alerts.frame.minX == 0 && alerts.frame.maxX == leave.frame.minX && leave.frame.maxX == size.width)
        #expect(alerts.frame.width == leave.frame.width)
        #expect(firstInk?.alphaComponent == 1 && lastInk?.alphaComponent == 1 && firstInk != lastInk)
        #expect(strip.button(at: CGPoint(x: leave.frame.midX, y: leave.frame.midY)) === leave)
        #expect(invoked == ["alerts", "leave"])
        #expect(alerts.acceptsFirstMouse(for: nil) && !leave.acceptsFirstMouse(for: nil))
    }

    /// The action edge tracks the reveal while the existing glyph and the start of the title stay visible.
    @Test(arguments: ComponentGalleryAppearance.allCases, [200, 260])
    func openSwipeRetainsTheGlyphAndTheStartOfTheTitle(appearance: ComponentGalleryAppearance, rowWidth: Int) throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: rowWidth, height: 28)
        let view = NSView(frame: bounds)
        let glyph = NSImageView(image: try #require(NSImage(systemSymbolName: "number", accessibilityDescription: nil)))
        let title = NSTextField(labelWithString: "Design notes and upcoming maintenance")
        title.font = .systemFont(ofSize: 14, weight: .bold)
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        let originalGlyph = CGRect(x: 22, y: 6, width: 16, height: 16)
        let originalTitle = CGRect(x: 46, y: 5, width: bounds.width - 62, height: 18)
        let prefix = "Design…".size(withAttributes: [.font: try #require(title.font)]).width
        let strip = RowSwipeActionsView(actions: [
            .init(title: "Hide Alerts", image: NSImage(systemSymbolName: "bell.slash.fill", accessibilityDescription: nil), fill: .systemIndigo, ink: .white) {},
            .init(title: "Leave", image: nil, fill: .systemRed, ink: .white) {},
        ], font: CenteredTextProbe.lato(12, .bold))
        let width = strip.width(in: bounds.width, titleInset: 34)
        view.addSubview(glyph)
        view.addSubview(title)
        view.addSubview(strip)

        // Act
        let halfway = RowSwipeActionsView.Reveal(in: bounds, leading: false, width: width, distance: width / 2, travel: 14, gap: 2)
        let opened = RowSwipeActionsView.Reveal(in: bounds, leading: false, width: width, distance: width, travel: 14, gap: 2)
        let fromLeading = RowSwipeActionsView.Reveal(in: bounds, leading: true, width: width, distance: width, travel: 14, gap: 2)
        glyph.frame = opened.frame(for: originalGlyph, truncates: false)
        title.frame = opened.frame(for: originalTitle, truncates: true)
        strip.frame = opened.actions
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in view })
        try RowsGalleryArtifact.write(bitmap, named: "open-swipe-\(rowWidth)", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsWide >= rowWidth)
        #expect(halfway.actions.minX == bounds.maxX - width / 2)
        #expect(halfway.frame(for: originalTitle, truncates: true).maxX < halfway.actions.minX)
        #expect(fromLeading.frame(for: originalGlyph, truncates: false).minX > fromLeading.actions.maxX)
        #expect(bounds.contains(glyph.frame) && glyph.frame.size == originalGlyph.size)
        #expect(title.frame.minX < originalTitle.minX && glyph.frame.maxX < title.frame.minX)
        #expect(title.frame.width >= ceil(prefix) + 4)
        #expect(title.frame.maxX + 2 == strip.frame.minX)
        #expect(strip.buttons.count == 2 && strip.buttons.allSatisfy {
            $0.frame.width >= ceil($0.attributedTitle.size().width) + 4 && $0.frame.height == 28
        })
        #expect(rowWidth == 200 || abs(strip.buttons[0].frame.width - strip.buttons[1].frame.width) <= 0.5)
    }
}
