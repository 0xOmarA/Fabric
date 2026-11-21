import AppKit
import FabricComponents
import Testing

/// The open conversation row's solid action strip in both display appearances.
@MainActor
struct RowSwipeActionsGalleryTests {
    /// Buttons use separate full-height backgrounds and a shared boundary, with their ordinary widths and actions.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func swipeCommandsAreSolidFromEdgeToEdge(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        var invoked: [String] = []
        let strip = RowSwipeActionsView(actions: [
            .init(title: "Hide Alerts", image: NSImage(systemSymbolName: "bell.slash.fill", accessibilityDescription: nil), fill: .systemIndigo, ink: .white) {
                invoked.append("alerts")
            },
            .init(title: "Leave", image: nil, fill: .systemRed, ink: .white) { invoked.append("leave") },
        ])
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
        #expect(alerts.frame.width > leave.frame.width)
        #expect(firstInk?.alphaComponent == 1 && lastInk?.alphaComponent == 1 && firstInk != lastInk)
        #expect(strip.button(at: CGPoint(x: leave.frame.midX, y: leave.frame.midY)) === leave)
        #expect(invoked == ["alerts", "leave"])
    }
}
